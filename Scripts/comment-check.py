#!/usr/bin/env python3
import ast
import io
import os
import re
import sys
import tokenize
from pathlib import Path

SKIP_DIRS = {
    ".git",
    ".build",
    "DerivedData",
    ".swiftpm",
    "node_modules",
    "vendor",
    "third_party",
    "dist",
}
SKIP_EXT_DIRS = (".xcodeproj", ".xcworkspace", ".xcframework", ".framework")
GENERATED = re.compile(r"Code generated .* DO NOT EDIT|@generated|DO NOT EDIT")
DIRECTIVE = re.compile(
    r"^(?://|/\*+!?|\#+)\s*(?:"
    r"nolint|lint:ignore|eslint|biome-ignore|@ts-|prettier-ignore|istanbul|[cv]8\s+ignore|"
    r"stylelint|noqa|pragma|-\*-|vim?:|shellcheck|hadolint|cloud-config|yamllint|zizmor|"
    r"actionlint|tflint-ignore|renovate[\w-]*:|yaml-language-server|kics|checkov:|tfsec:|"
    r"trivy:|nosec|gitleaks:allow|cspell|spell-checker|swiftlint:|swift-format-ignore|"
    r"swiftformat:|swift-tools-version|periphery:|SPDX-License-Identifier|Copyright|@license|"
    r"@preserve|type:\s|pyright:|mypy:|pylint:|ruff:|fmt:\s*(?:on|off|skip)|isort:|"
    r"@vite-ignore|webpack|[\#@]__PURE__|@jsx|<reference|@flow)",
    re.I,
)
LICENSE = re.compile(r"SPDX-License-Identifier|Copyright (?:\(c\)|\d{4})", re.I)
PINNED = re.compile(r"@[0-9a-f]{40}\b|@sha256:[0-9a-f]{64}|sha256:[0-9a-f]{64}")
PEP723 = re.compile(r"^# /// script$.*?^# ///$", re.M | re.S)


def is_directive(text, line_text, row):
    first = text.strip().splitlines()[0] if text.strip() else ""
    if row == 0 and first.startswith("#!"):
        return True
    if DIRECTIVE.match(first) or LICENSE.search(text):
        return True
    if PINNED.search(line_text):
        return True
    return False


def check_python(rel, src):
    errors = []
    lines = src.splitlines()
    pep723 = set()
    for m in PEP723.finditer(src):
        a = src.count("\n", 0, m.start())
        pep723.update(range(a, a + m.group().count("\n") + 1))
    for tok in tokenize.generate_tokens(io.StringIO(src).readline):
        if tok.type == tokenize.COMMENT:
            row = tok.start[0] - 1
            if row in pep723:
                continue
            line_text = lines[row] if row < len(lines) else ""
            if not is_directive(tok.string, line_text, row):
                errors.append((rel, row + 1, tok.string.strip()[:120]))
    try:
        tree = ast.parse(src)
    except SyntaxError:
        return errors
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            if (
                node.body
                and isinstance(node.body[0], ast.Expr)
                and isinstance(node.body[0].value, ast.Constant)
                and isinstance(node.body[0].value.value, str)
            ):
                row = node.body[0].lineno
                text = node.body[0].value.value.strip().splitlines()[0][:120] if node.body[0].value.value.strip() else '""'
                errors.append((rel, row, text))
    return errors


def check_c_style(rel, src, is_swift=False):
    errors = []
    lines = src.splitlines()
    n = len(src)
    i = 0
    row = 0
    while i < n:
        ch = src[i]
        if ch == "\n":
            row += 1
            i += 1
            continue
        if is_swift and ch == "#":
            hashes = 0
            while i + hashes < n and src[i + hashes] == "#":
                hashes += 1
            if i + hashes < n and src[i + hashes] in ('"', "/"):
                delim = src[i + hashes]
                if delim == '"' and src[i + hashes : i + hashes + 3] == '"""':
                    end_tok = '"""' + "#" * hashes
                    j = src.find(end_tok, i + hashes + 3)
                    end = n if j == -1 else j + len(end_tok)
                    row += src.count("\n", i, end)
                    i = end
                    continue
                if delim == "/":
                    end_tok = "/" + "#" * hashes
                    j = src.find(end_tok, i + hashes + 1)
                    end = n if j == -1 else j + len(end_tok)
                    row += src.count("\n", i, end)
                    i = end
                    continue
                end_tok = '"' + "#" * hashes
                j = src.find(end_tok, i + hashes + 1)
                end = n if j == -1 else j + len(end_tok)
                row += src.count("\n", i, end)
                i = end
                continue
        if ch == '"' and src[i : i + 3] == '"""':
            i += 3
            while i < n:
                if src[i] == "\\":
                    i += 2
                elif src[i : i + 3] == '"""':
                    i += 3
                    break
                else:
                    if src[i] == "\n":
                        row += 1
                    i += 1
            continue
        if ch in ('"', "'", "`") and not (is_swift and ch in ("'", "`")):
            quote = ch
            i += 1
            while i < n:
                if src[i] == "\\":
                    i += 2
                elif src[i] == quote:
                    i += 1
                    break
                else:
                    if src[i] == "\n":
                        row += 1
                    i += 1
            continue
        if ch == "/" and i + 1 < n and src[i + 1] == "/":
            j = src.find("\n", i)
            end = n if j == -1 else j
            text = src[i:end]
            line_text = lines[row] if row < len(lines) else ""
            if not is_directive(text, line_text, row):
                errors.append((rel, row + 1, text.strip()[:120]))
            i = end
            continue
        if ch == "/" and i + 1 < n and src[i + 1] == "*":
            start_row = row
            start_i = i
            depth = 1
            i += 2
            while i < n and depth > 0:
                if is_swift and src[i : i + 2] == "/*":
                    depth += 1
                    i += 2
                elif src[i : i + 2] == "*/":
                    depth -= 1
                    i += 2
                else:
                    if src[i] == "\n":
                        row += 1
                    i += 1
            text = src[start_i:i]
            line_text = lines[start_row] if start_row < len(lines) else ""
            if not is_directive(text, line_text, start_row):
                errors.append((rel, start_row + 1, text.strip().splitlines()[0][:120]))
            continue
        if ch == "/" and not is_swift:
            prev = src[:i].rstrip()
            if not prev or prev[-1] in "(=,:;[!&|?{\n":
                j = i + 1
                in_class = False
                closed = False
                while j < n and src[j] != "\n":
                    if src[j] == "\\":
                        j += 2
                        continue
                    if src[j] == "[":
                        in_class = True
                    elif src[j] == "]":
                        in_class = False
                    elif src[j] == "/" and not in_class:
                        i = j + 1
                        closed = True
                        break
                    j += 1
                if closed:
                    continue
        i += 1
    return errors


def check_shell(rel, src):
    errors = []
    heredoc = None
    for row, line in enumerate(src.splitlines()):
        if heredoc is not None:
            if line.strip() == heredoc:
                heredoc = None
            continue
        m = re.search(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", line)
        in_single = False
        in_double = False
        i = 0
        n = len(line)
        while i < n:
            ch = line[i]
            if ch == "\\" and not in_single:
                i += 2
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
            elif ch == '"' and not in_single:
                in_double = not in_double
            elif ch == "#" and not in_single and not in_double:
                if i == 0 or line[i - 1].isspace():
                    text = line[i:]
                    if not is_directive(text, line, row):
                        errors.append((rel, row + 1, text.strip()[:120]))
                    break
            i += 1
        if m and not in_single and not in_double:
            heredoc = m.group(1)
    return errors


def check_yaml(rel, src):
    errors = []
    for row, line in enumerate(src.splitlines()):
        in_single = False
        in_double = False
        i = 0
        n = len(line)
        while i < n:
            ch = line[i]
            if ch == "\\" and in_double:
                i += 2
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
            elif ch == '"' and not in_single:
                in_double = not in_double
            elif ch == "#" and not in_single and not in_double:
                if i == 0 or line[i - 1].isspace():
                    text = line[i:]
                    if not is_directive(text, line, row):
                        errors.append((rel, row + 1, text.strip()[:120]))
                    break
            i += 1
    return errors


def iter_files(root):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(
            d for d in dirnames if d not in SKIP_DIRS and not d.endswith(SKIP_EXT_DIRS)
        )
        for name in sorted(filenames):
            p = Path(dirpath) / name
            rel = p.relative_to(root).as_posix()
            if rel.startswith("Tests/fixtures/") or "/fixtures/" in rel:
                continue
            yield rel, p


def main():
    root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path.cwd().resolve()
    errors = []
    for rel, path in iter_files(root):
        ext = path.suffix.lower()
        if ext not in {".swift", ".py", ".sh", ".js", ".mjs", ".ts", ".yml", ".yaml"}:
            continue
        try:
            src = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        if GENERATED.search(src[:600]):
            continue
        if ext == ".py":
            errors.extend(check_python(rel, src))
        elif ext == ".swift":
            errors.extend(check_c_style(rel, src, is_swift=True))
        elif ext in {".js", ".mjs", ".ts"}:
            errors.extend(check_c_style(rel, src, is_swift=False))
        elif ext == ".sh":
            errors.extend(check_shell(rel, src))
        elif ext in {".yml", ".yaml"}:
            errors.extend(check_yaml(rel, src))
    for rel, line, text in errors:
        print(f"{rel}:{line}: error: comment not allowed: {text}", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
