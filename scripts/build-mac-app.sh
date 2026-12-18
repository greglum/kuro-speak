#!/bin/sh
# Builds a Release copy of Kuro Speak for this Mac at build/Kuro Speak.app.
# It is signed ad hoc, so it needs no Apple developer account. macOS asks for
# Microphone and Accessibility again after each rebuild.
set -eu

if [ "$#" -ne 0 ]; then
    echo "Usage: $0" >&2
    exit 2
fi

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
derived="$project_dir/DerivedData/MacApp"
app="$project_dir/build/Kuro Speak.app"

(cd "$project_dir" && xcodegen generate --spec project.yml)

xcodebuild -project "$project_dir/PromptDictation.xcodeproj" \
    -scheme PromptDictationMac \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$derived" \
    -clonedSourcePackagesDirPath "$project_dir/DerivedData/SourcePackages" \
    -quiet build CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=

rm -rf -- "$app"
mkdir -p "$project_dir/build"
ditto "$derived/Build/Products/Release/Kuro Speak.app" "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
