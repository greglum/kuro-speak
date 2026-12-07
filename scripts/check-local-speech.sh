#!/bin/sh
set -eu

offline=0
if [ "$#" -eq 1 ] && [ "$1" = "--offline" ]; then
    offline=1
elif [ "$#" -ne 0 ]; then
    echo "Usage: $0 [--offline]" >&2
    exit 2
fi

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)

python3 -B "$project_dir/scripts/check-config-and-privacy.py" "$project_dir"

scratch=$(mktemp -d "${TMPDIR:-/tmp}/prompt-dictation.XXXXXX")
child_pid=""
cleanup() {
    if [ -n "$child_pid" ]; then
        kill -TERM "$child_pid" 2>/dev/null || true
        wait "$child_pid" 2>/dev/null || true
        child_pid=""
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'cleanup; trap - EXIT INT; kill -INT "$$"' INT
trap 'cleanup; trap - EXIT TERM; kill -TERM "$$"' TERM
trap 'cleanup; trap - EXIT HUP; kill -HUP "$$"' HUP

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
    "$project_dir/Shared/TranscriptPolish.swift" \
    "$project_dir/Shared/KeyboardSession.swift" \
    "$project_dir/scripts/CheckLocalSpeech.swift" \
    "$project_dir/scripts/CheckTranscriptPolish.swift" \
    -o "$scratch/transcribe"
if [ "$offline" -eq 1 ]; then
    set -- "" "$scratch" --offline
else
    say -v Samantha -o "$scratch/fixture.aiff" 'Review the blue and green changes in the Swift project.'
    set -- "$scratch/fixture.aiff" "$scratch"
fi
set +e
/usr/bin/perl -e 'alarm 120; exec @ARGV' "$scratch/transcribe" "$@" &
child_pid=$!
wait "$child_pid"
rc=$?
child_pid=""
set -e
if [ "$rc" -eq 142 ]; then
    echo "Local speech fixture timed out after 120s" >&2
fi
exit "$rc"
