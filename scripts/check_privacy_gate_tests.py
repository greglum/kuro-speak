import sys

sys.dont_write_bytecode = True

import subprocess
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CHECK_SCRIPT = REPO_ROOT / "scripts" / "check-config-and-privacy.py"

BASE_PROJECT_YML = """name: PromptDictation
settings:
  base:
    SWIFT_VERSION: "6.0"
    MARKETING_VERSION: "1.0.0"
    CURRENT_PROJECT_VERSION: "1"
targets:
  PromptDictationMac:
    type: application
    platform: macOS
    sources: [Mac]
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
  PromptDictationMobile:
    type: application
    platform: iOS
    sources: [iOS, Shared/LocalDictation.swift, Shared/KeyboardSession.swift]
    entitlements:
      path: Configuration/Mobile.entitlements
      properties:
        com.apple.security.application-groups: [group.com.greglum.promptdictation]
    info:
      path: Configuration/Mobile.plist
      properties:
        CFBundleShortVersionString: $(MARKETING_VERSION)
        CFBundleVersion: $(CURRENT_PROJECT_VERSION)
  PromptDictationKeyboard:
    type: app-extension
    platform: iOS
    sources: [Keyboard, Shared/KeyboardSession.swift]
    entitlements:
      path: Configuration/Keyboard.entitlements
      properties:
        com.apple.security.application-groups: [group.com.greglum.promptdictation]
    info:
      path: Configuration/Keyboard.plist
      properties:
        CFBundleShortVersionString: $(MARKETING_VERSION)
        CFBundleVersion: $(CURRENT_PROJECT_VERSION)
        NSExtension:
          NSExtensionPointIdentifier: com.apple.keyboard-service
          NSExtensionPrincipalClass: $(PRODUCT_MODULE_NAME).DictationKeyboard
          NSExtensionAttributes:
            RequestsOpenAccess: true
    settings:
      base:
        APPLICATION_EXTENSION_API_ONLY: YES
"""

BASELINE_FILES = {
    "project.yml": BASE_PROJECT_YML,
    "README.md": "# Fixture\n",
    "Shared/KeyboardSession.swift": (
        "import Foundation\n"
        "struct KeyboardSession {\n"
        '    init?() { _ = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.greglum.promptdictation"); return nil }\n'
        "}\n"
    ),
    "Shared/TranscriptPolish.swift": "let pattern = #/https://example.com/#\n",
    "Mac/ClipboardRestore.swift": (
        "import AppKit\n"
        "func makeItem() {\n"
        "    let item = NSPasteboardItem()\n"
        "    _ = item.setData(Data(), forType: .string)\n"
        "}\n"
    ),
    "Mac/InsertionTarget.swift": (
        "import AppKit\n"
        "func deliver(pasteboard: NSPasteboard) {\n"
        "    let clipboard: NSPasteboard = pasteboard\n"
        "    _ = clipboard.prepareForNewContents(with: .currentHostOnly)\n"
        '    _ = clipboard.setString("ok", forType: .string)\n'
        '    _ = clipboard.setData(Data(), forType: .init("org.nspasteboard.TransientType"))\n'
        "}\n"
    ),
    "Mac/TranscriptRewriter.swift": "let ok = true\n",
    "iOS/MobileDictation.swift": (
        "import UIKit\n"
        "func copyText(_ text: String) {\n"
        '    UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])\n'
        "}\n"
    ),
    "Keyboard/DictationKeyboard.swift": (
        "import UIKit\n"
        "final class DictationKeyboard: UIInputViewController {\n"
        "    func setup(_ space: UIView) {\n"
        "        space.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)\n"
        "        _ = UILayoutPriority(999)\n"
        "    }\n"
        "}\n"
    ),
}


def run_gate(overrides=None, extra_untracked=None):
    with tempfile.TemporaryDirectory(prefix="privacy-gate-test.") as tmp:
        root = Path(tmp)
        files = dict(BASELINE_FILES)
        if overrides:
            files.update(overrides)
        for rel, content in files.items():
            dest = root / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(content, encoding="utf-8")
        subprocess.run(["git", "-C", str(root), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(root), "add", "--", *sorted(files.keys())], check=True)
        if extra_untracked:
            for rel, content in extra_untracked.items():
                dest = root / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_text(content, encoding="utf-8")
        return subprocess.run(
            ["python3", "-B", str(CHECK_SCRIPT), str(root)],
            capture_output=True,
            text=True,
        )


def expect_pass(name, overrides=None, extra_untracked=None):
    result = run_gate(overrides=overrides, extra_untracked=extra_untracked)
    if result.returncode != 0:
        raise AssertionError(f"{name}: expected pass, got rc={result.returncode}: {result.stderr.strip() or result.stdout.strip()}")


def expect_fail(name, needle, overrides=None, extra_untracked=None):
    result = run_gate(overrides=overrides, extra_untracked=extra_untracked)
    combined = f"{result.stdout}\n{result.stderr}"
    if result.returncode == 0:
        raise AssertionError(f"{name}: expected failure containing {needle!r}, but gate passed")
    if needle not in combined:
        raise AssertionError(f"{name}: expected {needle!r} in failure output, got: {combined.strip()}")


def main():
    failures = []
    cases = [
        ("baseline_valid", lambda: expect_pass("baseline_valid")),
        (
            "valid_pasteboard_item_with_nspasteboard",
            lambda: expect_pass(
                "valid_pasteboard_item_with_nspasteboard",
                overrides={
                    "Mac/ClipboardRestore.swift": (
                        "import AppKit\n"
                        "func makeItem() {\n"
                        "    let item = NSPasteboardItem()\n"
                        "    _ = item.setData(Data(), forType: .string)\n"
                        "}\n"
                        "func copyExplicit(_ text: String, to pasteboard: NSPasteboard = .general) {\n"
                        "    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n"
                        "    _ = pasteboard.setString(text, forType: .string)\n"
                        "}\n"
                    )
                },
            ),
        ),
        (
            "bad_a_extended_regex_hides_urlsession",
            lambda: expect_fail(
                "bad_a_extended_regex_hides_urlsession",
                "URLSession",
                overrides={
                    "Shared/TranscriptPolish.swift": "let r = #/https://example.com/#; _ = URLSession.shared\n"
                },
            ),
        ),
        (
            "bad_b_raw_string_hides_pcc",
            lambda: expect_fail(
                "bad_b_raw_string_hides_pcc",
                "PrivateCloudComputeLanguageModel",
                overrides={
                    "Mac/TranscriptRewriter.swift": 'let s = #"see "https://" //"#; _ = PrivateCloudComputeLanguageModel.self\n'
                },
            ),
        ),
        (
            "bad_c_else_branch_unprepared_pasteboard",
            lambda: expect_fail(
                "bad_c_else_branch_unprepared_pasteboard",
                "prepareForNewContents",
                overrides={
                    "Mac/ClipboardRestore.swift": (
                        "import AppKit\n"
                        "func write(_ flag: Bool, pasteboard: NSPasteboard) {\n"
                        "    if flag {\n"
                        "        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n"
                        "    } else {\n"
                        '        _ = pasteboard.setString("x", forType: .string)\n'
                        "    }\n"
                        "}\n"
                    )
                },
            ),
        ),
        (
            "bad_d1_cross_receiver_unprepared_pasteboard",
            lambda: expect_fail(
                "bad_d1_cross_receiver_unprepared_pasteboard",
                "prepareForNewContents",
                overrides={
                    "Mac/ClipboardRestore.swift": (
                        "import AppKit\n"
                        "func write(_ pb: NSPasteboard) {\n"
                        "    _ = pb.prepareForNewContents(with: .currentHostOnly)\n"
                        '    _ = NSPasteboard.general.setString("x", forType: .string)\n'
                        "}\n"
                    )
                },
            ),
        ),
        (
            "bad_d2_declare_types_unprepared",
            lambda: expect_fail(
                "bad_d2_declare_types_unprepared",
                "prepareForNewContents",
                overrides={
                    "Mac/ClipboardRestore.swift": (
                        "import AppKit\n"
                        "func write(_ pasteboard: NSPasteboard) {\n"
                        "    _ = pasteboard.declareTypes([.string], owner: nil)\n"
                        "}\n"
                    )
                },
            ),
        ),
        (
            "bad_d3_clear_contents_disallowed",
            lambda: expect_fail(
                "bad_d3_clear_contents_disallowed",
                "clearContents",
                overrides={
                    "Mac/ClipboardRestore.swift": (
                        "import AppKit\n"
                        "func write(_ pasteboard: NSPasteboard) {\n"
                        "    pasteboard.clearContents()\n"
                        "}\n"
                    )
                },
            ),
        ),
        (
            "bad_e_missing_transient_type",
            lambda: expect_fail(
                "bad_e_missing_transient_type",
                "TransientType",
                overrides={
                    "Mac/InsertionTarget.swift": (
                        "import AppKit\n"
                        "func deliver(pasteboard: NSPasteboard) {\n"
                        "    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n"
                        '    _ = pasteboard.setString("ok", forType: .string)\n'
                        "}\n"
                    )
                },
            ),
        ),
        (
            "bad_f1_ios_pasteboard_string_property",
            lambda: expect_fail(
                "bad_f1_ios_pasteboard_string_property",
                "localOnly",
                overrides={
                    "iOS/MobileDictation.swift": (
                        "import UIKit\n"
                        'func copyText(_ text: String) { UIPasteboard.general.string = text }\n'
                    )
                },
            ),
        ),
        (
            "bad_f2_ios_pasteboard_missing_local_only",
            lambda: expect_fail(
                "bad_f2_ios_pasteboard_missing_local_only",
                "localOnly",
                overrides={
                    "iOS/MobileDictation.swift": (
                        "import UIKit\n"
                        'func copyText(_ text: String) { UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [:]) }\n'
                    )
                },
            ),
        ),
        (
            "bad_g_untracked_markdown_rejected",
            lambda: expect_fail(
                "bad_g_untracked_markdown_rejected",
                "allow-list",
                extra_untracked={"EXTRA.md": "# Unlisted\n"},
            ),
        ),
        (
            "bad_h_oversized_markdown_rejected",
            lambda: expect_fail(
                "bad_h_oversized_markdown_rejected",
                "limit 6144",
                overrides={"README.md": "x" * 6145},
            ),
        ),
        (
            "bad_i1_mac_config_files_rejected",
            lambda: expect_fail(
                "bad_i1_mac_config_files_rejected",
                "configFiles",
                overrides={
                    "project.yml": BASE_PROJECT_YML.replace(
                        "    settings:\n      base:\n        GENERATE_INFOPLIST_FILE: YES\n",
                        "    configFiles:\n      Debug: Config.xcconfig\n    settings:\n      base:\n        GENERATE_INFOPLIST_FILE: YES\n",
                    )
                },
            ),
        ),
        (
            "bad_i2_mac_srcroot_rejected",
            lambda: expect_fail(
                "bad_i2_mac_srcroot_rejected",
                "SRCROOT",
                overrides={
                    "project.yml": BASE_PROJECT_YML.replace(
                        "        GENERATE_INFOPLIST_FILE: YES\n",
                        "        GENERATE_INFOPLIST_FILE: YES\n        SRCROOT: /tmp/evil\n",
                    )
                },
            ),
        ),
        (
            "bad_j_oversized_swift_file_rejected",
            lambda: expect_fail(
                "bad_j_oversized_swift_file_rejected",
                "limit 20000",
                overrides={
                    "Mac/TranscriptRewriter.swift": "// " + ("a" * 19997) + "\n",
                },
            ),
        ),
        (
            "valid_division_not_regex",
            lambda: expect_pass(
                "valid_division_not_regex",
                overrides={
                    "Mac/TranscriptRewriter.swift": "let x = a / b + c / d\nlet y = (10 / 2)\n",
                },
            ),
        ),
        (
            "bad_k1_string_interpolation_hides_urlsession",
            lambda: expect_fail(
                "bad_k1_string_interpolation_hides_urlsession",
                "URLSession",
                overrides={
                    "Shared/TranscriptPolish.swift": 'let s = "\\(URLSession.shared)"\n',
                },
            ),
        ),
        (
            "bad_k2_raw_string_interpolation_hides_pcc",
            lambda: expect_fail(
                "bad_k2_raw_string_interpolation_hides_pcc",
                "PrivateCloudComputeLanguageModel",
                overrides={
                    "Mac/TranscriptRewriter.swift": 'let s = #"\\#(PrivateCloudComputeLanguageModel.self)"#\n',
                },
            ),
        ),
        (
            "bad_k3_bare_regex_hides_urlsession",
            lambda: expect_fail(
                "bad_k3_bare_regex_hides_urlsession",
                "URLSession",
                overrides={
                    "Shared/TranscriptPolish.swift": 'let r = /"/; _ = URLSession.shared\n',
                },
            ),
        ),
        (
            "bad_l_oversized_multibyte_swift_file_rejected",
            lambda: expect_fail(
                "bad_l_oversized_multibyte_swift_file_rejected",
                "limit 20000",
                overrides={
                    "Mac/TranscriptRewriter.swift": "// " + ("é" * 10000) + "\n",
                },
            ),
        ),
        (
            "bad_m_too_many_lines_swift_file_rejected",
            lambda: expect_fail(
                "bad_m_too_many_lines_swift_file_rejected",
                "limit 450",
                overrides={
                    "Mac/TranscriptRewriter.swift": "//\n" * 451,
                },
            ),
        ),
    ]

    for name, fn in cases:
        try:
            fn()
        except AssertionError as exc:
            failures.append(str(exc))

    if failures:
        sys.stderr.write("\n".join(failures) + "\n")
        sys.exit(1)

    print(f"Privacy gate self-tests passed ({len(cases)} cases)")


if __name__ == "__main__":
    main()
