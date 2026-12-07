import sys

sys.dont_write_bytecode = True

import os
import re
import subprocess
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_project_config

os.chdir(sys.argv[1])


def fail(path, line, message):
    sys.exit(f"{path}:{line}: {message}")


swift_token = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|`?\w+`?|[^\s]')


def strip_swift_comments(source):
    out = []
    i, n, depth = 0, len(source), 0
    while i < n:
        if depth > 0:
            if source[i:i + 2] == "/*":
                depth += 1
                out.append("  ")
                i += 2
            elif source[i:i + 2] == "*/":
                depth -= 1
                out.append("  ")
                i += 2
            else:
                out.append("\n" if source[i] == "\n" else " ")
                i += 1
            continue
        if source[i:i + 3] == '"""':
            end = source.find('"""', i + 3)
            end = n if end == -1 else end + 3
            out.append(source[i:end])
            i = end
        elif source[i] == '"':
            j = i + 1
            while j < n:
                if source[j] == "\\":
                    j += 2
                elif source[j] == '"':
                    j += 1
                    break
                else:
                    j += 1
            out.append(source[i:j])
            i = j
        elif source[i:i + 2] == "//":
            j = source.find("\n", i + 2)
            j = n if j == -1 else j
            out.append(" " * (j - i))
            i = j
        elif source[i:i + 2] == "/*":
            depth = 1
            out.append("  ")
            i += 2
        else:
            out.append(source[i])
            i += 1
    return "".join(out)


def swift_tokens(path):
    try:
        source = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        fail(path, 1, str(error))
    cleaned = strip_swift_comments(source)
    matches = list(swift_token.finditer(cleaned))
    return source, matches, [m[0].strip("`") for m in matches]


def call_args(tokens, open_idx):
    if open_idx >= len(tokens) or tokens[open_idx] != "(":
        return []
    depth = 0
    for j in range(open_idx, len(tokens)):
        if tokens[j] == "(":
            depth += 1
        elif tokens[j] == ")":
            depth -= 1
            if depth == 0:
                return tokens[open_idx + 1:j]
    return tokens[open_idx + 1:]


def contains_subseq(seq, sub):
    m = len(sub)
    return any(seq[i:i + m] == sub for i in range(len(seq) - m + 1))


session_path = Path("Shared/KeyboardSession.swift")
source, matches, tokens = swift_tokens(session_path)
group_arguments = [
    i for i, token in enumerate(tokens)
    if token == "forSecurityApplicationGroupIdentifier" and tokens[i + 1:i + 2] == [":"]
]
if not group_arguments:
    fail(session_path, 1, "missing forSecurityApplicationGroupIdentifier App Group")
group = None
for i in group_arguments:
    line = source.count("\n", 0, matches[i].start()) + 1
    literal = re.fullmatch(r'"([^"\\\n]+)"', "".join(tokens[i + 2:i + 3]))
    if not literal or not literal[1].strip() or tokens[i + 3:i + 4] != [")"]:
        fail(session_path, line, "expected a non-empty App Group string literal")
    if group is not None and literal[1] != group:
        fail(session_path, line, f"App Group must be {group!r}, found {literal[1]!r}")
    group = literal[1]

check_project_config.check(group, fail)

prepare = ["prepareForNewContents", "(", "with", ":", ".", "currentHostOnly", ")"]
writes = {"setString", "setData", "writeObjects"}
for rel_dir in ("Mac", "Shared"):
    for path in sorted(Path(rel_dir).rglob("*.swift")):
        source, matches, tokens = swift_tokens(path)
        if "NSPasteboard" not in tokens:
            continue
        prepared = False
        for i, token in enumerate(tokens[:-1]):
            if token in ("func", "init", "deinit") and (i == 0 or tokens[i - 1] != "."):
                prepared = False
            if tokens[i:i + len(prepare)] == prepare:
                prepared = True
            if tokens[i + 1] != "(":
                continue
            if token == "clearContents":
                line = source.count("\n", 0, matches[i].start()) + 1
                fail(path, line, "NSPasteboard must use prepareForNewContents(with: .currentHostOnly) instead of clearContents()")
            if token in writes and not prepared:
                line = source.count("\n", 0, matches[i].start()) + 1
                fail(path, line, f"NSPasteboard {token} requires prepareForNewContents(with: .currentHostOnly)")

def split_top_level(tokens, sep=","):
    parts, cur, depth = [], [], 0
    for tok in tokens:
        if tok in ("(", "[", "{"):
            depth += 1
            cur.append(tok)
        elif tok in (")", "]", "}"):
            depth = max(0, depth - 1)
            cur.append(tok)
        elif tok == sep and depth == 0:
            parts.append(cur)
            cur = []
        else:
            cur.append(tok)
    if cur:
        parts.append(cur)
    return parts


def has_literal_local_only_true(call_tokens):
    for arg in split_top_level(call_tokens):
        if len(arg) < 4 or arg[:2] != ["options", ":"] or arg[2] != "[" or arg[-1] != "]":
            continue
        for entry in split_top_level(arg[3:-1]):
            if entry == [".", "localOnly", ":", "true"] or entry == ["UIPasteboard", ".", "OptionsKey", ".", "localOnly", ":", "true"]:
                return True
    return False


def pasteboard_receivers(tokens, type_name):
    names = {type_name}
    for i in range(len(tokens) - 3):
        if tokens[i] in ("let", "var"):
            if tokens[i + 2] == ":" and tokens[i + 3] == type_name:
                names.add(tokens[i + 1])
            elif tokens[i + 2] == "=" and type_name in tokens[i + 3:i + 8]:
                names.add(tokens[i + 1])
    return names


def receiver_key(tokens, dot_idx, receivers):
    if dot_idx < 1:
        return None
    prev = tokens[dot_idx - 1]
    if prev in receivers:
        return prev
    if prev == "general" and dot_idx >= 3 and tokens[dot_idx - 2] == "." and tokens[dot_idx - 3] in receivers:
        return f"{tokens[dot_idx - 3]}.general"
    return None


transient_type_args = {
    (".", "init", "(", '"org.nspasteboard.TransientType"', ")"),
    (".", "init", "(", "rawValue", ":", '"org.nspasteboard.TransientType"', ")"),
    ("NSPasteboard", ".", "PasteboardType", "(", '"org.nspasteboard.TransientType"', ")"),
    ("NSPasteboard", ".", "PasteboardType", "(", "rawValue", ":", '"org.nspasteboard.TransientType"', ")"),
}

insertion_path = Path("Mac/InsertionTarget.swift")
_, _, ins_tokens = swift_tokens(insertion_path)
mac_receivers = pasteboard_receivers(ins_tokens, "NSPasteboard")
prepared_scopes = [set()]
shadowed_scopes = [set()]
wrote_transient = False
for i, token in enumerate(ins_tokens):
    if token in ("func", "init", "deinit") and (i == 0 or ins_tokens[i - 1] != "."):
        prepared_scopes = [set()]
        shadowed_scopes = [set()]
    elif token == "{":
        prepared_scopes.append(set())
        shadowed_scopes.append(set())
    elif token == "}":
        if len(prepared_scopes) > 1:
            prepared_scopes.pop()
            shadowed_scopes.pop()
    elif token in ("let", "var") and i + 1 < len(ins_tokens):
        shadowed_scopes[-1].add(ins_tokens[i + 1])
        prepared_scopes[-1].discard(ins_tokens[i + 1])
    elif i + 1 < len(ins_tokens) and ins_tokens[i:i + len(prepare)] == prepare and i > 0 and ins_tokens[i - 1] == ".":
        recv = receiver_key(ins_tokens, i - 1, mac_receivers)
        if recv:
            prepared_scopes[-1].add(recv)
    elif i + 1 < len(ins_tokens) and token == "setData" and i > 0 and ins_tokens[i - 1] == "." and ins_tokens[i + 1] == "(":
        recv = receiver_key(ins_tokens, i - 1, mac_receivers)
        is_prepared = False
        if recv:
            for p_scope, s_scope in zip(reversed(prepared_scopes), reversed(shadowed_scopes)):
                if recv in p_scope:
                    is_prepared = True
                    break
                if recv in s_scope:
                    break
        if is_prepared:
            for arg in split_top_level(call_args(ins_tokens, i + 1)):
                if arg[:2] == ["forType", ":"] and tuple(arg[2:]) in transient_type_args:
                    wrote_transient = True
if not wrote_transient:
    fail(insertion_path, 1, 'automatic Mac pasteboard writes must call setData(..., forType: .init("org.nspasteboard.TransientType")) on the prepared pasteboard')

for rel_dir in ("iOS", "Keyboard", "Shared"):
    for path in sorted(Path(rel_dir).rglob("*.swift")):
        source, matches, tokens = swift_tokens(path)
        if "UIPasteboard" not in tokens:
            continue
        ios_receivers = pasteboard_receivers(tokens, "UIPasteboard")
        for i, token in enumerate(tokens[:-1]):
            if i == 0 or tokens[i - 1] != "." or receiver_key(tokens, i - 1, ios_receivers) is None:
                continue
            if tokens[i + 1:i + 3] == ["+", "="] or (tokens[i + 1] == "=" and tokens[i + 2:i + 3] != ["="]):
                line = source.count("\n", 0, matches[i].start()) + 1
                fail(path, line, f"UIPasteboard.{token} assignment syncs via Universal Clipboard; use setItems(..., options: [.localOnly: true])")
            elif tokens[i + 1] == "(":
                if token == "setItems":
                    if not has_literal_local_only_true(call_args(tokens, i + 1)):
                        line = source.count("\n", 0, matches[i].start()) + 1
                        fail(path, line, "UIPasteboard.setItems must explicitly pass options: [.localOnly: true]")
                else:
                    line = source.count("\n", 0, matches[i].start()) + 1
                    fail(path, line, f"UIPasteboard.{token}(...) is disallowed; use setItems(..., options: [.localOnly: true])")

forbidden_net = {"URLSession", "NWConnection", "CFNetwork", "Alamofire", "PrivateCloudComputeLanguageModel"}
for rel_dir in ("Shared", "Mac", "iOS", "Keyboard"):
    for path in sorted(Path(rel_dir).rglob("*.swift")):
        source, matches, tokens = swift_tokens(path)
        for i, token in enumerate(tokens):
            if token in forbidden_net:
                line = source.count("\n", 0, matches[i].start()) + 1
                fail(path, line, f"offline-only app target must not use network API `{token}`")
        line_count = len(source.splitlines())
        if line_count > 450:
            fail(path, line_count, f"Swift source file has {line_count} lines (limit 450); split by independent behavior")

kb_path = Path("Keyboard/DictationKeyboard.swift")
_, _, kb_tokens = swift_tokens(kb_path)
if not contains_subseq(kb_tokens, ["class", "DictationKeyboard", ":", "UIInputViewController"]):
    fail(kb_path, 1, "DictationKeyboard must declare class DictationKeyboard: UIInputViewController matching NSExtensionPrincipalClass")
has_horizontal_249 = any(
    kb_tokens[i:i + 4] == ["space", ".", "setContentHuggingPriority", "("]
    and split_top_level(call_args(kb_tokens, i + 3)) == [["UILayoutPriority", "(", "249", ")"], ["for", ":", ".", "horizontal"]]
    for i in range(len(kb_tokens) - 3)
)
if not has_horizontal_249:
    fail(kb_path, 1, "DictationKeyboard must keep space.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)")
if not contains_subseq(kb_tokens, ["UILayoutPriority", "(", "999", ")"]):
    fail(kb_path, 1, "DictationKeyboard must keep UILayoutPriority(999) for bottom-row Auto Layout")

git_md = subprocess.run(["git", "ls-files", "-z", "--", "*.md"], capture_output=True)
if git_md.returncode == 0:
    md_files = sorted(Path(p) for p in git_md.stdout.decode("utf-8").split("\0") if p)
else:
    ignored_top = {".git", "DerivedData", "PromptDictation.xcodeproj", "Configuration", "build"}
    md_files = sorted(p for p in Path(".").rglob("*.md") if p.parts[0] not in ignored_top)
allowed_md = {"README.md": 6144, "DESIGN.md": 6144, "HANDOFF.md": 6144}
for path in md_files:
    limit = allowed_md.get(path.as_posix())
    if limit is None:
        fail(path, 1, "markdown file is not on the repository allow-list")
    if path.is_file() and (size := path.stat().st_size) > limit:
        fail(path, 1, f"markdown file is {size} bytes (limit {limit})")

print("Config and privacy checks passed")
