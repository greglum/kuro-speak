#!/bin/sh
set -eu

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)

python3 - "$project_dir" <<'PY'
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError

os.chdir(sys.argv[1])


def fail(path, line, message):
    sys.exit(f"{path}:{line}: {message}")


# Use macOS's YAML parser for values and key locations.
yaml_path = "project.yml"
parsed = subprocess.run(["/usr/bin/ruby", "-rpsych", "-rjson", "-e", '''
def key_lines(node, prefix, lines)
  return unless node.is_a?(Psych::Nodes::Mapping)
  node.children.each_slice(2) do |key, value|
    path = prefix + key.value
    lines[path] = key.start_line + 1
    key_lines(value, path + "/", lines)
  end
end

path = ARGV.fetch(0)
begin
  source = File.read(path)
  project = Psych.safe_load(source)
  lines = {}
  key_lines(Psych.parse(source).root, "", lines) if project
  puts JSON.generate([project, lines])
rescue Psych::SyntaxError => error
  abort "#{path}:#{error.line}: #{error.problem}"
rescue Psych::Exception, SystemCallError => error
  abort "#{path}:1: #{error.message}"
end
''', yaml_path], capture_output=True, text=True)
if parsed.returncode:
    sys.exit(parsed.stderr.strip())
project, key_lines = json.loads(parsed.stdout)


def project_value(path):
    value, line, prefix = project, 1, ""
    for key in path.split("/"):
        prefix += key
        line = key_lines.get(prefix, line)
        value = value.get(key) if isinstance(value, dict) else None
        prefix += "/"
    return value, line


def check_project(path, expected):
    value, line = project_value(path)
    if value != expected:
        fail(yaml_path, line, f"{path} must be {expected!r}, found {value!r}")


def check_plist(path, expected):
    if not path.exists():
        return
    try:
        data = path.read_bytes()
        plist = plistlib.loads(data)
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError) as error:
        fail(path, getattr(error, "lineno", 1), f"invalid plist: {error}")
    for key, value in expected.items():
        actual = plist.get(key) if isinstance(plist, dict) else None
        if actual != value:
            key_offset = data.find(f"<key>{key}</key>".encode())
            line = data.count(b"\n", 0, key_offset) + 1 if key_offset >= 0 else 1
            fail(path, line, f"{key} must be {value!r}, found {actual!r}")


swift_token = re.compile(r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\])*"|`?\w+`?|[^\s]', re.S)


def swift_tokens(path):
    try:
        source = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        fail(path, 1, str(error))
    matches = [m for m in swift_token.finditer(source) if not m[0].startswith(("//", "/*"))]
    return source, matches, [m[0].strip("`") for m in matches]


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

group_key = "com.apple.security.application-groups"
versions = {"CFBundleShortVersionString": "MARKETING_VERSION", "CFBundleVersion": "CURRENT_PROJECT_VERSION"}
for key in versions.values():
    value, line = project_value(f"settings/base/{key}")
    if type(value) not in (str, int, float) or not str(value).strip():
        fail(yaml_path, line, f"settings/base/{key} must define a version")
version_values = {key: f"$({setting})" for key, setting in versions.items()}
for target in ("Mobile", "Keyboard"):
    prefix = f"targets/PromptDictation{target}"
    check_project(f"{prefix}/entitlements/properties/{group_key}", [group])
    for key, value in version_values.items():
        check_project(f"{prefix}/info/properties/{key}", value)
    check_plist(Path(f"Configuration/{target}.entitlements"), {group_key: [group]})
    check_plist(Path(f"Configuration/{target}.plist"), version_values)

check_project("targets/PromptDictationMac/settings/base/GENERATE_INFOPLIST_FILE", True)
check_project("targets/PromptDictationKeyboard/settings/base/APPLICATION_EXTENSION_API_ONLY", True)
check_project("targets/PromptDictationKeyboard/info/properties/NSExtension/NSExtensionAttributes/RequestsOpenAccess", True)

prepare = ["prepareForNewContents", "(", "with", ":", ".", "currentHostOnly", ")"]
writes = {"setString", "setData", "writeObjects"}
for path in sorted(Path("Mac").rglob("*.swift")):
    source, matches, tokens = swift_tokens(path)
    if "NSPasteboard" not in tokens:
        continue
    prepared = False
    for i, token in enumerate(tokens[:-1]):
        if token in ("func", "init", "deinit"):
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

insertion_path = Path("Mac/InsertionTarget.swift")
ins_source, _, ins_tokens = swift_tokens(insertion_path)
if '"org.nspasteboard.TransientType"' not in ins_tokens:
    fail(insertion_path, 1, 'automatic Mac pasteboard writes must mark "org.nspasteboard.TransientType"')

for path in sorted(Path("iOS").rglob("*.swift")):
    source, matches, tokens = swift_tokens(path)
    if "UIPasteboard" not in tokens:
        continue
    if "localOnly" not in tokens:
        fail(path, 1, "UIPasteboard writes must set .localOnly: true via setItems(_:options:)")
    for i, token in enumerate(tokens[:-2]):
        if token == "string" and tokens[i + 1] == "=" and i > 0 and tokens[i - 1] == ".":
            line = source.count("\n", 0, matches[i].start()) + 1
            fail(path, line, "UIPasteboard.string = syncs via Universal Clipboard; use setItems(..., options: [.localOnly: true])")

forbidden_net = {"URLSession", "NWConnection", "CFNetwork", "Alamofire"}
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
kb_source, _, kb_tokens = swift_tokens(kb_path)
for prio in ("249", "999"):
    if ["UILayoutPriority", "(", prio, ")"] not in [kb_tokens[i:i + 4] for i in range(len(kb_tokens) - 3)]:
        fail(kb_path, 1, f"DictationKeyboard must keep UILayoutPriority({prio}) for bottom-row Auto Layout")

print("Config and privacy checks passed")
PY

scratch=$(mktemp -d "${TMPDIR:-/tmp}/prompt-dictation.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

xcrun swiftc -swift-version 6 -emit-sil "$project_dir/Shared/LocalDictation.swift" > "$scratch/local.sil"
if ! awk '
    /^\/\/ closure #/ {
        in_closure = 1
        expect_tap_isolation = ($0 == "// closure #1 in DictationMicrophone.makeTapBlock()")
        if (expect_tap_isolation) found_tap = 1
        next
    }
    expect_tap_isolation {
        if ($0 == "// Isolation: nonisolated") tap_nonisolated = 1
        expect_tap_isolation = 0
    }
    in_closure && /swift_task_isCurrentExecutor/ { bad_executor = 1 }
    /^} \/\/ end sil function/ { in_closure = 0; expect_tap_isolation = 0 }
    END {
        if (!found_tap) {
            print "Audio tap closure was not found in emitted SIL" > "/dev/stderr"
            exit 1
        }
        if (!tap_nonisolated) {
            print "Audio tap closure is not marked nonisolated in emitted SIL" > "/dev/stderr"
            exit 1
        }
        if (bad_executor) {
            print "Audio callback closure contains a Swift actor executor check" > "/dev/stderr"
            exit 1
        }
    }
' "$scratch/local.sil"; then
    exit 1
fi
echo "Audio tap isolation check passed"
xcrun swiftc -swift-version 6 \
    "$project_dir/Shared/LocalDictation.swift" \
    "$project_dir/Shared/KeyboardSession.swift" \
    "$project_dir/scripts/CheckLocalSpeech.swift" \
    -o "$scratch/transcribe"
if [ "${1:-}" = "--offline" ]; then
    set -- "" "$scratch" --offline
else
    say -v Samantha -o "$scratch/fixture.aiff" 'Review the blue and green changes in the Swift project.'
    set -- "$scratch/fixture.aiff" "$scratch"
fi
set +e
/usr/bin/perl -e 'alarm 120; exec @ARGV' "$scratch/transcribe" "$@"
rc=$?
set -e
if [ "$rc" -eq 142 ]; then
    echo "Local speech fixture timed out after 120s" >&2
fi
exit "$rc"
