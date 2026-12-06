#!/bin/sh
set -eu

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/prompt-dictation.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

say -v Samantha -o "$scratch/fixture.aiff" 'Review the blue and green changes in the Swift project.'
xcrun swiftc -swift-version 6 \
    "$project_dir/Shared/LocalDictation.swift" "$project_dir/scripts/CheckLocalSpeech.swift" \
    -o "$scratch/transcribe"
"$scratch/transcribe" "$scratch/fixture.aiff" "$scratch"
