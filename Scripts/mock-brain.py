# /// script
# requires-python = ">=3.9"
# ///
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

KEY = sys.argv[2] if len(sys.argv) > 2 else "psh-test-key"
MODELS = ["mock-denied", "claude-opus-5-5", "mock-embedding"]
VIEW = {
    "scroll up a page": "page_up",
    "scroll down to the input": "bottom",
    "show the keyboard": "show_keyboard",
}
DENIED = {
    "error": {
        "message": "this client key cannot use this model",
        "type": "permission_error",
        "code": "provider_not_allowed",
    }
}


def chunk(delta, finish=None):
    body = {
        "id": "chatcmpl-psh",
        "object": "chat.completion.chunk",
        "choices": [{"index": 0, "delta": delta, "finish_reason": finish}],
    }
    return f"data: {json.dumps(body)}\n\n".encode()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def authorized(self):
        if self.headers.get("Authorization") == f"Bearer {KEY}":
            return True
        self.reply(401, {"error": {"message": "bad key"}})
        return False

    def do_GET(self):
        if not self.authorized():
            return
        if self.path.endswith("/models"):
            self.reply(200, {"object": "list", "data": [{"id": model, "object": "model"} for model in MODELS]})
        else:
            self.reply(404, {"error": {"message": "not found"}})

    def do_POST(self):
        if not self.authorized():
            return
        length = int(self.headers.get("Content-Length", "0"))
        request = json.loads(self.rfile.read(length) or b"{}")
        if request.get("model") == "mock-denied":
            self.reply(403, DENIED)
            return
        last = (request.get("messages") or [{}])[-1]
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        said = last.get("content") or ""
        if last.get("role") == "tool":
            result = json.loads(said or "{}")
            if isinstance(result.get("agents"), list):
                text = "All quiet on localbox."
            elif result.get("source") == "phone":
                screen = result["screen"]
                if "New Codex fixture" in screen:
                    text = "Phone shows the new Codex."
                elif "VIEWROW400" in screen:
                    text = "Phone shows the last row."
                elif "VIEWROW" in screen:
                    text = "Phone shows history."
                else:
                    text = "Phone shows another tab."
            elif result.get("status") in ("needs_confirmation", "announced"):
                text = result.get("question") or result["announcement"]
            elif "error" in result:
                text = result["error"]
            elif result.get("opened") == "herdr_tab" and result.get("shown"):
                text = result["done"]
            elif "opened" in result:
                text = "Opened it."
            elif "done" in result:
                text = result["done"]
            else:
                text = "The agent list failed."
            parts = [chunk({"role": "assistant", "content": text}), chunk({}, "stop")]
        elif "[app: The user confirmed" in said or "went ahead as ordered" in said:
            parts = [chunk({"role": "assistant", "content": "Done."}), chunk({}, "stop")]
        else:
            name, arguments = "list_agents", {}
            if said.startswith("open a shell tab called "):
                name, arguments = "new_session", {"kind": "shell_tab", "name": said.split()[-1]}
            elif said == "open a new codex tab":
                name, arguments = "new_session", {"kind": "herdr_tab", "agent": "codex"}
            elif said.startswith("close the "):
                name, arguments = "close", {"target": said[len("close the "):]}
            elif said in VIEW:
                name, arguments = "view", {"action": VIEW[said]}
            elif said == "read this screen":
                name = "read_screen"
            elif said.startswith("go to the "):
                name, arguments = "focus_session", {"target": said[len("go to the "):]}
            call = {
                "index": 0,
                "id": "call_psh",
                "type": "function",
                "function": {"name": name, "arguments": json.dumps(arguments)},
            }
            parts = [
                chunk({"role": "assistant", "content": "Hmm, let me check."}),
                chunk({"tool_calls": [call]}),
                chunk({}, "tool_calls"),
            ]
        for part in parts + [b"data: [DONE]\n\n"]:
            self.wfile.write(part)
            self.wfile.flush()


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
