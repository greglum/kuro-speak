#!/bin/sh
set -eu

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)

for script in "$project_dir"/scripts/*.sh; do
    sh -n "$script"
done

xcodegen generate --spec "$project_dir/project.yml" --project "$project_dir"

xcodebuild -project "$project_dir/PromptDictation.xcodeproj" \
    -scheme PromptDictationMac \
    -destination 'generic/platform=macOS' \
    -quiet build CODE_SIGNING_ALLOWED=NO

xcodebuild -project "$project_dir/PromptDictation.xcodeproj" \
    -scheme PromptDictationMobile \
    -destination 'generic/platform=iOS Simulator' \
    -quiet build CODE_SIGNING_ALLOWED=NO

xcodebuild -project "$project_dir/PromptDictation.xcodeproj" \
    -scheme PromptDictationMobile \
    -destination 'generic/platform=iOS' \
    -quiet build CODE_SIGNING_ALLOWED=NO

sh "$project_dir/scripts/check-local-speech.sh" "$@"
