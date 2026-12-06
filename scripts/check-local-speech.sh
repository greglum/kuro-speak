#!/bin/sh
set -eu

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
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
