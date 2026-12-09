import contextlib
import io
import json
import os
import runpy
import sys
import tempfile
import types
import unittest
import urllib.error
import urllib.parse
import urllib.request
from unittest import mock

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "asc-compliance.py")
REJECTION = b'{"errors":[{"status":"422","code":"STATE_ERROR","detail":"build is already in review"}]}'


def fake_cryptography():
    key = types.SimpleNamespace(sign=lambda data, algorithm: b"")
    primitives = types.ModuleType("cryptography.hazmat.primitives")
    primitives.hashes = types.SimpleNamespace(SHA256=lambda: None)
    primitives.serialization = types.SimpleNamespace(load_pem_private_key=lambda data, password: key)
    asymmetric = types.ModuleType("cryptography.hazmat.primitives.asymmetric")
    asymmetric.ec = types.SimpleNamespace(ECDSA=lambda algorithm: None)
    asymmetric.utils = types.SimpleNamespace(decode_dss_signature=lambda der: (1, 2))
    return {
        "cryptography": types.ModuleType("cryptography"),
        "cryptography.hazmat": types.ModuleType("cryptography.hazmat"),
        "cryptography.hazmat.primitives": primitives,
        "cryptography.hazmat.primitives.asymmetric": asymmetric,
    }


class Response(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


class FakeASC:
    def __init__(self, state_after_rejection):
        self.state_after_rejection = state_after_rejection
        self.states = {"ios": "READY_FOR_BETA_SUBMISSION", "mac": "READY_FOR_BETA_SUBMISSION"}
        self.submitted = []

    def urlopen(self, req):
        method = req.get_method()
        url = urllib.parse.urlsplit(req.full_url)
        path = url.path.removeprefix("/v1")
        body = json.loads(req.data) if req.data else None
        if path == "/betaAppReviewSubmissions":
            build = body["data"]["relationships"]["build"]["data"]["id"]
            if build == "ios":
                self.states[build] = self.state_after_rejection
                raise urllib.error.HTTPError(req.full_url, 422, "Unprocessable Entity", {}, io.BytesIO(REJECTION))
            self.states[build] = "WAITING_FOR_BETA_REVIEW"
            self.submitted.append(build)
            return Response(b"{}")
        if method != "GET":
            return Response(b"")
        if path == "/apps":
            data = [{"id": "app"}]
        elif path == "/builds":
            data = [{"id": i, "attributes": {"usesNonExemptEncryption": False}} for i in self.states]
        elif path == "/betaGroups":
            data = [{"id": "friends"}]
        elif path.endswith("/buildBetaDetail"):
            data = {"attributes": {"externalBuildState": self.states[path.split("/")[2]]}}
        elif path.endswith("/betaBuildLocalizations"):
            data = [{"id": "loc"}]
        else:
            data = {"attributes": {"processingState": "VALID"}}
        return Response(json.dumps({"data": data}).encode())


class SubmissionTests(unittest.TestCase):
    def run_script(self, asc):
        stderr = io.StringIO()
        stdout = io.StringIO()
        with tempfile.TemporaryDirectory() as home:
            os.makedirs(os.path.join(home, ".appstoreconnect", "private_keys"))
            open(os.path.join(home, ".appstoreconnect", "private_keys", "AuthKey_K.p8"), "w").close()
            env = {"HOME": home, "ASC_KEY_ID": "K", "ASC_ISSUER_ID": "I"}
            code = 0
            with mock.patch.dict(os.environ, env), mock.patch.dict(sys.modules, fake_cryptography()), mock.patch.object(
                sys, "argv", [SCRIPT, "1"]
            ), mock.patch.object(urllib.request, "urlopen", asc.urlopen), mock.patch(
                "time.sleep"
            ), contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                try:
                    runpy.run_path(SCRIPT, run_name="__main__")
                except SystemExit as exc:
                    code = exc.code
        return code, stdout.getvalue(), stderr.getvalue()

    def test_rejected_submission_of_a_build_already_in_review_succeeds(self):
        asc = FakeASC("WAITING_FOR_BETA_REVIEW")
        code, out, err = self.run_script(asc)
        self.assertFalse(code)
        self.assertIn("already submitted to beta review: WAITING_FOR_BETA_REVIEW", out)
        self.assertIn(REJECTION.decode(), err)
        self.assertEqual(asc.submitted, ["mac"])

    def test_other_rejected_submission_fails_and_logs_the_body(self):
        asc = FakeASC("READY_FOR_BETA_SUBMISSION")
        code, _, err = self.run_script(asc)
        self.assertIn("HTTP 422", str(code))
        self.assertIn("POST /betaAppReviewSubmissions: HTTP 422: " + REJECTION.decode(), err)


if __name__ == "__main__":
    unittest.main()
