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


REGEX_PREFIX_TOKENS = {
    "=", "(", "[", "{", ",", ":", ";", "?", "!", "&", "|", "+", "-", "*", "%",
    "<", ">", "~", "^", "return", "case", "try", "await", "throw", "in",
    "where", "if", "guard", "while",
}


def _consume_bare_regex(source, start):
    n = len(source)
    j = start + 1
    if j >= n or source[j] in ("/", "*", " ", "\t", "\n", "\r"):
        return None
    in_class = False
    paren_depth = 0
    while j < n:
        ch = source[j]
        if ch in ("\n", "\r"):
            return None
        if ch == "\\":
            if j + 1 >= n or source[j + 1] in ("\n", "\r"):
                return None
            j += 2
            continue
        if ch == "[":
            in_class = True
        elif ch == "]" and in_class:
            in_class = False
        elif ch == "(" and not in_class:
            paren_depth += 1
        elif ch == ")" and not in_class:
            if paren_depth == 0:
                return None  # an operator argument like `reduce(1.0, /)`, not a regex
            paren_depth -= 1
        elif ch == "/" and not in_class:
            return j + 1
        j += 1
    return None


def _scan_string(source, start, hashes, offsets, tokens):
    n = len(source)
    quote_start = start + hashes
    is_multiline = source[quote_start:quote_start + 3] == '"""'
    delim_len = 3 if is_multiline else 1
    close = ('"""' if is_multiline else '"') + ("#" * hashes)
    esc_prefix = "\\" + ("#" * hashes)
    interp = esc_prefix + "("
    j = quote_start + delim_len
    seg_start = start
    has_interp = False
    while j < n:
        if source.startswith(interp, j):
            has_interp = True
            if j > seg_start:
                offsets.append(seg_start)
                tokens.append(source[seg_start:j])
            j = _scan_swift_into(source, j + len(interp), offsets, tokens, stop_on_rparen=True)
            seg_start = j
            continue
        if source.startswith(esc_prefix, j):
            j = min(n, j + len(esc_prefix) + 1)
            continue
        if source.startswith(close, j):
            end = j + len(close)
            if not has_interp:
                offsets.append(start)
                tokens.append(source[start:end])
            elif end > seg_start:
                offsets.append(seg_start)
                tokens.append(source[seg_start:end])
            return end
        if not is_multiline and source[j] in ("\n", "\r"):
            end = j + 1
            offsets.append(seg_start)
            tokens.append(source[seg_start:end])
            return end
        j += 1
    offsets.append(seg_start)
    tokens.append(source[seg_start:n])
    return n


def _consume_extended_regex(source, start, hashes):
    n = len(source)
    close = "/" + ("#" * hashes)
    j = start + hashes + 1
    while j < n:
        if source[j] == "\\":
            j += 2
        elif source[j:j + len(close)] == close:
            return j + len(close)
        else:
            j += 1
    return n


def _scan_swift_into(source, start, offsets, tokens, stop_on_rparen=False):
    i, n, depth, paren_depth = start, len(source), 0, 0
    while i < n:
        if depth > 0:
            if source[i:i + 2] == "/*":
                depth += 1
                i += 2
            elif source[i:i + 2] == "*/":
                depth -= 1
                i += 2
            else:
                i += 1
            continue
        if source[i:i + 2] == "//":
            j = source.find("\n", i + 2)
            i = n if j == -1 else j + 1
            continue
        if source[i:i + 2] == "/*":
            depth = 1
            i += 2
            continue
        hashes = 0
        while i + hashes < n and source[i + hashes] == "#":
            hashes += 1
        if hashes > 0 and i + hashes < n:
            nxt = source[i + hashes]
            if nxt == '"':
                i = _scan_string(source, i, hashes, offsets, tokens)
                continue
            if nxt == "/":
                end = _consume_extended_regex(source, i, hashes)
                offsets.append(i)
                tokens.append(source[i:end])
                i = end
                continue
        if source[i] == '"':
            i = _scan_string(source, i, 0, offsets, tokens)
            continue
        # A postfix `!` (force unwrap, as in `a!/2`) is followed by division, not a regex.
        postfix_bang = tokens and tokens[-1] == "!" and offsets[-1] > 0 and (source[offsets[-1] - 1].isalnum() or source[offsets[-1] - 1] in "_)]}\"`")
        if source[i] == "/" and (not tokens or tokens[-1] in REGEX_PREFIX_TOKENS) and not postfix_bang:
            end = _consume_bare_regex(source, i)
            if end is not None:
                offsets.append(i)
                tokens.append(source[i:end])
                i = end
                continue
        if source[i].isspace():
            i += 1
            continue
        if source[i] == "`":
            m = re.match(r'`?\w+`?', source[i:])
            end = i + (m.end() if m else 1)
            offsets.append(i)
            tokens.append(source[i:end].strip("`"))
            i = end
            continue
        if source[i].isalnum() or source[i] == "_":
            j = i + 1
            while j < n and (source[j].isalnum() or source[j] == "_"):
                j += 1
            offsets.append(i)
            tokens.append(source[i:j])
            i = j
            continue
        if stop_on_rparen:
            if source[i] == "(":
                paren_depth += 1
            elif source[i] == ")":
                if paren_depth == 0:
                    return i + 1
                paren_depth -= 1
        offsets.append(i)
        tokens.append(source[i])
        i += 1
    return n


def scan_swift(source):
    offsets, tokens = [], []
    _scan_swift_into(source, 0, offsets, tokens)
    return offsets, tokens


def swift_tokens(path):
    try:
        source = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        fail(path, 1, str(error))
    offsets, tokens = scan_swift(source)
    return source, offsets, tokens


def line_at(source, offsets, idx):
    return source.count("\n", 0, offsets[idx]) + 1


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
source, offsets, tokens = swift_tokens(session_path)
group_arguments = [
    i for i, token in enumerate(tokens)
    if token == "forSecurityApplicationGroupIdentifier" and tokens[i + 1:i + 2] == [":"]
]
if not group_arguments:
    fail(session_path, 1, "missing forSecurityApplicationGroupIdentifier App Group")
group = None
for i in group_arguments:
    line = line_at(source, offsets, i)
    literal = re.fullmatch(r'"([^"\\\n]+)"', "".join(tokens[i + 2:i + 3]))
    if not literal or not literal[1].strip() or tokens[i + 3:i + 4] != [")"]:
        fail(session_path, line, "expected a non-empty App Group string literal")
    if group is not None and literal[1] != group:
        fail(session_path, line, f"App Group must be {group!r}, found {literal[1]!r}")
    group = literal[1]

check_project_config.check(group, fail)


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


def is_ident(tok):
    return bool(tok) and (tok[0].isalpha() or tok[0] == "_")


def plain_receiver(tokens, member_idx):
    """`x` in `x.member`; None for `x?.`, `(x).`, `f().`, `a.b.` and other spellings."""
    if member_idx < 2 or tokens[member_idx - 1] != "." or not is_ident(tokens[member_idx - 2]):
        return None
    if member_idx >= 3 and tokens[member_idx - 3] == ".":
        return None
    return tokens[member_idx - 2]


prepare = ["prepareForNewContents", "(", "with", ":", ".", "currentHostOnly", ")"]
mac_writes = {"setString", "setData", "setPropertyList", "writeObjects", "declareTypes", "writeFileContents", "writeFileWrapper"}
transient_type_args = {
    (".", "init", "(", '"org.nspasteboard.TransientType"', ")"),
    (".", "init", "(", "rawValue", ":", '"org.nspasteboard.TransientType"', ")"),
    ("NSPasteboard", ".", "PasteboardType", "(", '"org.nspasteboard.TransientType"', ")"),
    ("NSPasteboard", ".", "PasteboardType", "(", "rawValue", ":", '"org.nspasteboard.TransientType"', ")"),
}
transient_message = 'automatic Mac pasteboard writes must call setData(..., forType: .init("org.nspasteboard.TransientType")) on the prepared pasteboard'

# Deny by default in files that name NSPasteboard: each write (call or unapplied reference) needs a plain
# receiver prepared in the same or an enclosing block. In InsertionTarget, each prepared receiver that is
# written must be marked transient before the prepare's block closes. Known limits (deliberate evasion,
# out of scope for a source scan): shadowing NSPasteboardItem with a typealias or function; a name declared
# as NSPasteboardItem anywhere in a file exempts every same-named receiver there; prepare and write in
# different `switch` cases, ternary arms, or under `#if false`; rebinding a prepared name (let/var/if let,
# `for`, closure or tuple parameters, reassigning a var); the transient marker in a nested branch;
# backtick-shadowed `true`; writes through a pasteboard in a file that never names NSPasteboard; and
# remote URLs built from variables or `\u{}` escapes.
insertion_path = Path("Mac/InsertionTarget.swift")
for rel_dir in ("Mac", "Shared"):
    for path in sorted(Path(rel_dir).rglob("*.swift")):
        if not path.is_file():
            continue
        source, offsets, tokens = swift_tokens(path)
        if "clearContents" in tokens:
            fail(path, line_at(source, offsets, tokens.index("clearContents")), "NSPasteboard must use prepareForNewContents(with: .currentHostOnly) instead of clearContents()")
        is_insertion = path == insertion_path
        if "NSPasteboard" not in tokens:
            if is_insertion:
                fail(path, 1, transient_message)
            continue
        items = {
            tokens[k + 1] for k in range(len(tokens) - 3) if tokens[k] in ("let", "var")
            and (tokens[k + 2:k + 5] == ["=", "NSPasteboardItem", "("] or tokens[k + 2:k + 4] == [":", "NSPasteboardItem"])
        }
        scopes = [{}]  # per block: prepared receiver -> [prepare token index, marked transient, written]
        marked_any = False

        def check_marked(scope):
            for prep_idx, marked, written in scope.values():
                if is_insertion and written and not marked:
                    fail(path, line_at(source, offsets, prep_idx), 'each prepareForNewContents in InsertionTarget needs setData(..., forType: .init("org.nspasteboard.TransientType")) on that pasteboard in the same block')

        for i, token in enumerate(tokens):
            if token == "{":
                scopes.append({})
            elif token == "}" and len(scopes) > 1:
                check_marked(scopes.pop())
            elif tokens[i:i + len(prepare)] == prepare:
                if recv := plain_receiver(tokens, i):
                    scopes[-1][recv] = [i, False, False]
            elif token in mac_writes and (i == 0 or tokens[i - 1] != "func"):
                recv = plain_receiver(tokens, i)
                if recv in items:
                    continue
                entry = next((s[recv] for s in reversed(scopes) if recv in s), None)
                if entry is None:
                    fail(path, line_at(source, offsets, i), f"NSPasteboard {token} requires a plain receiver prepared with prepareForNewContents(with: .currentHostOnly)")
                entry[2] = True
                if token == "setData" and any(
                    arg[:2] == ["forType", ":"] and tuple(arg[2:]) in transient_type_args
                    for arg in split_top_level(call_args(tokens, i + 1))
                ):
                    entry[1] = marked_any = True
        for scope in scopes:
            check_marked(scope)
        if is_insertion and not marked_any:
            fail(path, 1, transient_message)

# Deny by default: iOS code may name UIPasteboard only as UIPasteboard.general.setItems(...) or UIPasteboard.OptionsKey.
for rel_dir in ("iOS", "Keyboard", "Shared"):
    for path in sorted(Path(rel_dir).rglob("*.swift")):
        if not path.is_file():
            continue
        source, offsets, tokens = swift_tokens(path)
        for i, token in enumerate(tokens):
            if token != "UIPasteboard":
                continue
            if tokens[i + 1:i + 3] == [".", "OptionsKey"]:
                continue
            if tokens[i + 1:i + 6] != [".", "general", ".", "setItems", "("]:
                fail(path, line_at(source, offsets, i), "UIPasteboard is allowed only as UIPasteboard.general.setItems(..., options: [.localOnly: true]); reads, other writes, and injected or stored pasteboards are rejected on purpose because they can sync via Universal Clipboard")
            if not has_literal_local_only_true(call_args(tokens, i + 5)):
                fail(path, line_at(source, offsets, i), "UIPasteboard.setItems must explicitly pass options: [.localOnly: true]")

forbidden_net = {
    "URLSession", "NSURLSession", "NSURLConnection", "NWConnection", "NWListener", "NWBrowser", "CFNetwork",
    "Alamofire", "WKWebView", "AsyncImage", "PrivateCloudComputeLanguageModel",
    "getStreamsToHost", "CFStreamCreatePairWithSocketToHost",
}
forbidden_imports = {"Network", "WebKit", "CFNetwork", "FoundationNetworking"}
import_kinds = {"typealias", "struct", "class", "enum", "protocol", "let", "var", "func"}
remote_url_literal = re.compile(r'#*"{1,3}\s*(https?|wss?)://', re.IGNORECASE)
for rel_dir in check_project_config.SCANNED_DIRS:
    for path in sorted(Path(rel_dir).rglob("*.swift")):
        if not path.is_file():
            continue
        source, offsets, tokens = swift_tokens(path)
        for i, token in enumerate(tokens):
            if token in forbidden_net:
                fail(path, line_at(source, offsets, i), f"offline-only app target must not use network API `{token}`")
            if token == "import":
                module = tokens[i + 2] if tokens[i + 1:i + 2] and tokens[i + 1] in import_kinds else "".join(tokens[i + 1:i + 2])
                if module in forbidden_imports:
                    fail(path, line_at(source, offsets, i), f"offline-only app target must not import `{module}`")
            if token == "string" and tokens[i + 1:i + 2] == [":"] and i >= 2 and tokens[i - 1] == "(" and (tokens[i - 4] if tokens[i - 3:i - 1] == [".", "init"] else tokens[i - 2]) in ("URL", "URLComponents", "NSURL", "NSURLComponents"):
                j = i + 2
                while tokens[j:j + 1] == ["("]:
                    j += 1
                if remote_url_literal.match("".join(tokens[j:j + 1])):
                    fail(path, line_at(source, offsets, i), "offline-only app target must not build a remote URL from a string literal")
        line_count = len(source.splitlines())
        if line_count > 450:
            fail(path, line_count, f"Swift source file has {line_count} lines (limit 450); split by independent behavior")
        byte_size = path.stat().st_size
        if byte_size > 20000:
            fail(path, 1, f"Swift source file is {byte_size} bytes (limit 20000); split by independent behavior")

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

markdown_suffixes = {".md", ".markdown", ".mdown", ".mkd", ".mkdn", ".mdx", ".mdwn", ".mdtxt"}
git_files = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], capture_output=True)
if git_files.returncode == 0:
    all_files = {Path(p) for p in git_files.stdout.decode("utf-8").split("\0") if p}
else:
    ignored_top = {".git", "DerivedData", "PromptDictation.xcodeproj", "Configuration", "build"}
    all_files = {p for p in Path(".").rglob("*") if p.parts[0] not in ignored_top}
md_files = sorted(p for p in all_files if p.suffix.lower() in markdown_suffixes)
allowed_md = {"README.md": 6144, "DESIGN.md": 6144, "HANDOFF.md": 6144}
for path in md_files:
    if not path.is_file():
        continue
    limit = allowed_md.get(path.as_posix())
    if limit is None:
        fail(path, 1, "markdown file is not on the repository allow-list")
    if (size := path.stat().st_size) > limit:
        fail(path, 1, f"markdown file is {size} bytes (limit {limit})")

print("Config and privacy checks passed")
