#!/bin/sh
set -eu

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/prompt-dictation.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

say -v Samantha -o "$scratch/fixture.aiff" 'Review the blue and green changes in the Swift project.'
xcrun swiftc -swift-version 6 -emit-sil "$project_dir/Shared/LocalDictation.swift" > "$scratch/local.sil"
if awk '/^\/\/ closure #/,/^} \/\/ end sil function/' "$scratch/local.sil" | grep -q 'swift_task_isCurrentExecutor'; then
    echo "Audio callback closure contains a Swift actor executor check" >&2
    exit 1
fi
echo "Audio tap isolation check passed"
xcrun swiftc -swift-version 6 \
    "$project_dir/Shared/LocalDictation.swift" \
    "$project_dir/Shared/KeyboardSession.swift" \
    "$project_dir/scripts/CheckLocalSpeech.swift" \
    -o "$scratch/transcribe"
set +e
/usr/bin/perl -e 'alarm 120; exec @ARGV' "$scratch/transcribe" "$scratch/fixture.aiff" "$scratch"
rc=$?
set -e
if [ "$rc" -eq 142 ]; then
    echo "Local speech fixture timed out after 120s" >&2
fi
exit "$rc"
