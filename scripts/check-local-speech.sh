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
python3 -B "$project_dir/scripts/check_privacy_gate_tests.py"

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
# Under bash 3.2 an unbound-variable error exits with the trap's status, so the trap must fail unless the run finished.
completed=0
trap 'cleanup; [ "$completed" -eq 1 ] || exit 1' EXIT
trap 'cleanup; trap - EXIT INT; kill -INT "$$"' INT
trap 'cleanup; trap - EXIT TERM; kill -TERM "$$"' TERM
trap 'cleanup; trap - EXIT HUP; kill -HUP "$$"' HUP

check_tap_isolation() {
    awk -v tap_header="$2" -v all_closures="$3" '
    /^\/\/ closure #/ {
        expect_tap_isolation = ($0 == tap_header)
        in_closure = all_closures || expect_tap_isolation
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
    ' "$1"
}

xcrun swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -target arm64-apple-macosx26.0 -swift-version 6 -parse-as-library -wmo -module-name LocalAudioCheck -emit-sil \
    "$project_dir/Shared/DictationError.swift" \
    "$project_dir/Shared/LocalDictation.swift" > "$scratch/local.sil"
check_tap_isolation "$scratch/local.sil" "// closure #1 in DictationMicrophone.makeTapBlock()" 1
echo "Audio tap isolation check passed"

xcrun swiftc -swift-version 6 -parse-as-library -wmo -module-name MacAudioCheck \
    -target arm64-apple-macosx26.0 -emit-sil \
    "$project_dir/Mac/AudioInputDevices.swift" \
    "$project_dir/Mac/MacAudioCapture.swift" \
    "$project_dir/Shared/DictationError.swift" > "$scratch/mac-audio.sil"
check_tap_isolation "$scratch/mac-audio.sil" "// closure #1 in MacAudioCapture.makeTapBlock(for:)" 1
echo "Mac audio tap isolation check passed"

locate_shelfwake() {
    for candidate in \
        "${SHELFWAKE_PATH:-}" \
        "$project_dir/DerivedData/SourcePackages/checkouts/shelfwake" \
        "$project_dir/../shelfwake"
    do
        if [ -n "$candidate" ] && [ -f "$candidate/Package.swift" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

shelfwake_dir=$(locate_shelfwake || true)
if [ -z "$shelfwake_dir" ]; then
    echo "Shelfwake Swift package checkout not found; run scripts/verify.sh --offline or set SHELFWAKE_PATH" >&2
    exit 1
fi

swift build --package-path "$shelfwake_dir" \
    --scratch-path "$scratch/shelfwake-build" \
    --product Kuroform >/dev/null
shelfwake_bin=$(swift build --show-bin-path --package-path "$shelfwake_dir" \
    --scratch-path "$scratch/shelfwake-build")

if [ -d "$shelfwake_bin/Modules" ] && [ -e "$shelfwake_bin/Modules/Kuroform.swiftmodule" ]; then
    shelfwake_mod_dir="$shelfwake_bin/Modules"
else
    shelfwake_mod_dir="$shelfwake_bin"
fi
# Older SwiftPM (Xcode 26) builds no library for an automatic product, so archive the target's objects.
if [ ! -f "$shelfwake_bin/libKuroform.a" ] && [ ! -f "$shelfwake_bin/Kuroform.o" ] && [ -d "$shelfwake_bin/Kuroform.build" ]; then
    libtool -static -o "$shelfwake_bin/libKuroform.a" "$shelfwake_bin"/Kuroform.build/*.o
fi

if [ -f "$shelfwake_bin/libKuroform.a" ]; then
    shelfwake_link="$shelfwake_bin/libKuroform.a"
elif [ -f "$shelfwake_bin/Kuroform.o" ]; then
    shelfwake_link="$shelfwake_bin/Kuroform.o"
else
    echo "Kuroform compiled binary not found in $shelfwake_bin" >&2
    exit 1
fi

if [ ! -d "$shelfwake_bin/Kuroform_Kuroform.bundle" ]; then
    echo "Kuroform resource bundle not found in $shelfwake_bin" >&2
    exit 1
fi
cp -R "$shelfwake_bin/Kuroform_Kuroform.bundle" "$scratch/"

xcrun swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -target arm64-apple-macosx26.0 -swift-version 6 -parse-as-library -warnings-as-errors \
    -I "$shelfwake_mod_dir" \
    "$project_dir/scripts/CheckMacDesktop.swift" \
    "$project_dir/scripts/CheckMacClipboard.swift" \
    "$project_dir/scripts/CheckRewriteGuard.swift" \
    "$project_dir/Mac/MacSettings.swift" \
    "$project_dir/Mac/DictationHistory.swift" \
    "$project_dir/Mac/TranscriptRewriter.swift" \
    "$project_dir/Mac/DictationHotKey.swift" \
    "$project_dir/Mac/ClipboardRestore.swift" \
    "$project_dir/Mac/InsertionTarget.swift" \
    "$project_dir/Mac/DesignTokens.swift" \
    "$project_dir/Mac/DictationHUD.swift" \
    "$project_dir/Mac/PermissionStatus.swift" \
    "$project_dir/Mac/WindowHost.swift" \
    "$project_dir/Mac/AudioInputDevices.swift" \
    "$project_dir/Mac/SpeechAssets.swift" \
    "$project_dir/Mac/MacAudioCapture.swift" \
    "$project_dir/Mac/StreamingSpeech.swift" \
    "$project_dir/Mac/MacDictationSession.swift" \
    "$project_dir/Mac/MacDictation.swift" \
    "$project_dir/Mac/ExplicitCopyDecision.swift" \
    "$project_dir/Mac/ShortcutRecorderField.swift" \
    "$project_dir/Mac/SettingsView.swift" \
    "$project_dir/Mac/RecentHistorySettings.swift" \
    "$project_dir/Mac/DictionaryRulesSettings.swift" \
    "$project_dir/Mac/OnboardingView.swift" \
    "$project_dir/Shared/DictationError.swift" \
    "$project_dir/Shared/DictionaryRuleEditing.swift" \
    "$project_dir/Shared/TranscriptPolish.swift" \
    "$shelfwake_link" \
    -o "$scratch/check-mac-desktop"

run_fixture() {
    fixture_label=$1
    shift
    /usr/bin/perl -e 'alarm 120; exec @ARGV; exit 127' "$@" &
    child_pid=$!
    rc=0
    wait "$child_pid" || rc=$?
    child_pid=""
    if [ "$rc" -eq 142 ]; then
        echo "$fixture_label fixture timed out after 120s" >&2
    fi
    return "$rc"
}

run_fixture "Mac desktop" "$scratch/check-mac-desktop"

xcrun swiftc -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -target arm64-apple-macosx26.0 -swift-version 6 -warnings-as-errors \
    "$project_dir/Shared/DictationError.swift" \
    "$project_dir/Shared/LocalDictation.swift" \
    "$project_dir/Shared/TranscriptPolish.swift" \
    "$project_dir/Shared/KeyboardSession.swift" \
    "$project_dir/iOS/CompanionTextPreferences.swift" \
    "$project_dir/scripts/CheckLocalSpeech.swift" \
    "$project_dir/scripts/CheckTranscriptPolish.swift" \
    -o "$scratch/transcribe"
if [ "$offline" -eq 1 ]; then
    set -- "" "$scratch" --offline
else
    say -v Samantha -o "$scratch/fixture.aiff" 'Review the blue and green changes in the Swift project.'
    set -- "$scratch/fixture.aiff" "$scratch"
fi
run_fixture "Local speech" "$scratch/transcribe" "$@"
completed=1
