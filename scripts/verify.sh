#!/bin/sh
set -eu

if [ "$#" -ne 0 ] && { [ "$#" -ne 1 ] || [ "$1" != "--offline" ]; }; then
    echo "Usage: $0 [--offline]" >&2
    exit 2
fi

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)

for script in "$project_dir"/scripts/*.sh; do
    sh -n "$script"
done

(cd "$project_dir" && xcodegen generate --spec project.yml)

source_packages="$project_dir/DerivedData/SourcePackages"

xcodebuild -project "$project_dir/PromptDictation.xcodeproj" \
    -scheme PromptDictationMac \
    -destination 'generic/platform=macOS' \
    -clonedSourcePackagesDirPath "$source_packages" \
    -quiet build CODE_SIGNING_ALLOWED=NO

xcodebuild -project "$project_dir/PromptDictation.xcodeproj" \
    -scheme PromptDictationMobile \
    -destination 'generic/platform=iOS Simulator' \
    -clonedSourcePackagesDirPath "$source_packages" \
    -quiet build CODE_SIGNING_ALLOWED=NO

xcodebuild -project "$project_dir/PromptDictation.xcodeproj" \
    -scheme PromptDictationMobile \
    -destination 'generic/platform=iOS' \
    -clonedSourcePackagesDirPath "$source_packages" \
    -quiet build CODE_SIGNING_ALLOWED=NO

exec sh "$project_dir/scripts/check-local-speech.sh" "$@"
