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


MAC_CLIP = "Mac/ClipboardRestore.swift"
MAC_INS = "Mac/InsertionTarget.swift"
MAC_REW = "Mac/TranscriptRewriter.swift"
POLISH = "Shared/TranscriptPolish.swift"
IOS = "iOS/MobileDictation.swift"


def mac_func(body, params="_ pasteboard: NSPasteboard"):
    return f"import AppKit\nfunc write({params}) {{\n{body}}}\n"


def ios_copy(body):
    return f"import UIKit\nfunc copyText(_ text: String) {{ {body} }}\n"


def yml(old, new):
    assert old in BASE_PROJECT_YML, old
    return {"project.yml": BASE_PROJECT_YML.replace(old, new, 1)}


SHELFWAKE = "packages:\n  Shelfwake:\n    url: https://github.com/greglum/shelfwake.git\n    exactVersion: 0.3.0\n"
BAD_PBXPROJ = (
    "// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tobjectVersion = 77;\n\tobjects = {\n"
    '\t\tAAA = {isa = PBXProject; projectDirPath = "/tmp/evil"; projectRoot = ""; targets = (); buildConfigurationList = BBB;};\n'
    "\t};\n\trootObject = AAA;\n}\n"
)

# (name, needle or None for expected pass, tracked overrides, untracked extras)
CASES = [
    ("baseline_valid", None, {}, {}),
    ("valid_pasteboard_item_with_nspasteboard", None, {MAC_CLIP: BASELINE_FILES[MAC_CLIP] + (
        "func copyExplicit(_ text: String, to pasteboard: NSPasteboard = .general) {\n"
        "    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n"
        "    _ = pasteboard.setString(text, forType: .string)\n}\n")}, {}),
    ("bad_a_extended_regex_hides_urlsession", "URLSession", {POLISH: "let r = #/https://example.com/#; _ = URLSession.shared\n"}, {}),
    ("bad_b_raw_string_hides_pcc", "PrivateCloudComputeLanguageModel", {MAC_REW: 'let s = #"see "https://" //"#; _ = PrivateCloudComputeLanguageModel.self\n'}, {}),
    ("bad_c_else_branch_unprepared_pasteboard", "prepareForNewContents", {MAC_CLIP: mac_func(
        "    if flag {\n        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n"
        '    } else {\n        _ = pasteboard.setString("x", forType: .string)\n    }\n', "_ flag: Bool, pasteboard: NSPasteboard")}, {}),
    ("bad_d1_cross_receiver_unprepared_pasteboard", "prepareForNewContents", {MAC_CLIP: mac_func(
        '    _ = pb.prepareForNewContents(with: .currentHostOnly)\n    _ = NSPasteboard.general.setString("x", forType: .string)\n', "_ pb: NSPasteboard")}, {}),
    ("bad_d2_declare_types_unprepared", "prepareForNewContents", {MAC_CLIP: mac_func("    _ = pasteboard.declareTypes([.string], owner: nil)\n")}, {}),
    ("bad_d3_clear_contents_disallowed", "clearContents", {MAC_CLIP: mac_func("    pasteboard.clearContents()\n")}, {}),
    ("bad_e_missing_transient_type", "TransientType", {MAC_INS: mac_func(
        '    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n    _ = pasteboard.setString("ok", forType: .string)\n')}, {}),
    ("bad_f1_ios_pasteboard_string_property", "localOnly", {IOS: ios_copy("UIPasteboard.general.string = text")}, {}),
    ("bad_f2_ios_pasteboard_missing_local_only", "localOnly", {IOS: ios_copy('UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [:])')}, {}),
    ("bad_g_untracked_markdown_rejected", "allow-list", {}, {"EXTRA.md": "# Unlisted\n"}),
    ("bad_h_oversized_markdown_rejected", "limit 6144", {"README.md": "x" * 6145}, {}),
    ("bad_i1_mac_config_files_rejected", "configFiles", yml(
        "    settings:\n      base:\n        GENERATE_INFOPLIST_FILE: YES\n",
        "    configFiles:\n      Debug: Config.xcconfig\n    settings:\n      base:\n        GENERATE_INFOPLIST_FILE: YES\n"), {}),
    ("bad_i2_mac_srcroot_rejected", "SRCROOT", yml("        GENERATE_INFOPLIST_FILE: YES\n", "        GENERATE_INFOPLIST_FILE: YES\n        SRCROOT: /tmp/evil\n"), {}),
    ("bad_j_oversized_swift_file_rejected", "limit 20000", {MAC_REW: "// " + ("a" * 19997) + "\n"}, {}),
    ("valid_division_not_regex", None, {MAC_REW: "let x = a / b + c / d\nlet y = (10 / 2)\n"}, {}),
    ("bad_k1_string_interpolation_hides_urlsession", "URLSession", {POLISH: 'let s = "\\(URLSession.shared)"\n'}, {}),
    ("bad_k2_raw_string_interpolation_hides_pcc", "PrivateCloudComputeLanguageModel", {MAC_REW: 'let s = #"\\#(PrivateCloudComputeLanguageModel.self)"#\n'}, {}),
    ("bad_k3_bare_regex_hides_urlsession", "URLSession", {POLISH: 'let r = /"/; _ = URLSession.shared\n'}, {}),
    ("bad_l_oversized_multibyte_swift_file_rejected", "limit 20000", {MAC_REW: "// " + ("é" * 10000) + "\n"}, {}),
    ("bad_m_too_many_lines_swift_file_rejected", "limit 450", {MAC_REW: "//\n" * 451}, {}),
    # Class 1: network APIs, imports, and remote URL literals.
    *[(f"bad_n_network_{name}", name, {POLISH: f"let t = {name}.self\n"}, {})
      for name in ("NWListener", "NWBrowser", "NSURLConnection", "WKWebView", "AsyncImage")],
    *[(f"bad_n_import_{mod}", f"import `{mod}`", {POLISH: f"import {mod}\n"}, {}) for mod in ("Network", "WebKit")],
    ("bad_n_import_kind_network", "import `Network`", {POLISH: "@preconcurrency import struct Network.NWEndpoint\n"}, {}),
    ("bad_n_remote_contents_of", "remote URL", {POLISH: 'let d = try? Data(contentsOf: URL(string: "https://example.com/x")!)\n'}, {}),
    ("bad_n_http_url_literal", "remote URL", {POLISH: 'let u = URL(string: "http://example.com")\n'}, {}),
    *[(f"bad_n_remote_{name}", "remote URL", {POLISH: f"let u = URL(string: {lit})\n"}, {}) for name, lit in (
        ("multiline", '"""\nhttps://example.com/x\n"""'), ("raw_multiline", '#"""\nhttps://example.com/x\n"""#'),
        ("parenthesized", '("https://example.com/x")'))],
    ("valid_n_local_urls", None, {POLISH: (
        'let u = URL(string: "x-apple.systempreferences:com.apple.preference.security")\n'
        'let d = try? Data(contentsOf: URL(fileURLWithPath: "/tmp/x"))\n'
        'let s = NSAttributedString(string: "https://example.com")\n')}, {}),
    # Class 2: pasteboard spellings that dodge receiver tracking.
    ("bad_o_mac_optional_set_string", "prepareForNewContents", {MAC_CLIP: mac_func('    _ = pb?.setString("x", forType: .string)\n', "_ pb: NSPasteboard?")}, {}),
    ("bad_o_mac_optional_clear_contents", "clearContents", {MAC_CLIP: mac_func("    _ = pb?.clearContents()\n", "_ pb: NSPasteboard?")}, {}),
    ("bad_o_mac_paren_set_string", "prepareForNewContents", {MAC_CLIP: mac_func('    _ = (NSPasteboard.general).setString("x", forType: .string)\n', "")}, {}),
    ("valid_o_nested_func_keeps_prepare", None, {MAC_CLIP: mac_func(
        "    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n    func helper() {}\n"
        '    if true { _ = pasteboard.setString("x", forType: .string) }\n    [1].forEach { n in _ = n }\n')}, {}),
    ("valid_o_if_let_keeps_outer_prepare", None, {MAC_CLIP: mac_func(
        "    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n"
        '    if let pasteboard = Optional(pasteboard) { _ = pasteboard }\n    _ = pasteboard.setString("x", forType: .string)\n')}, {}),
    ("bad_o_mac_unapplied_set_string", "prepareForNewContents", {MAC_CLIP: mac_func(
        '    let put = NSPasteboard.general.setString\n    _ = put("x", .string)\n', "")}, {}),
    ("bad_o_mac_write_file_contents", "prepareForNewContents", {MAC_CLIP: mac_func('    _ = pasteboard.writeFileContents("/tmp/x")\n')}, {}),
    ("valid_o_set_string_without_nspasteboard", None, {MAC_REW: (
        'struct Cache { func setString(_ s: String) {} }\nfunc use(_ c: Cache) { c.setString("ok") }\n')}, {}),
    ("bad_o_mac_helper_set_string", "prepareForNewContents", {MAC_CLIP: (
        "import AppKit\nfunc board() -> NSPasteboard { .general }\n"
        'func write() { _ = board().setString("x", forType: .string) }\n')}, {}),
    ("bad_o_ios_optional_string", "localOnly", {IOS: ios_copy("let p: UIPasteboard? = .general; p?.string = text")}, {}),
    ("bad_o_ios_paren_string", "localOnly", {IOS: ios_copy("(UIPasteboard.general).string = text")}, {}),
    ("bad_o_ios_items_append", "localOnly", {IOS: ios_copy('UIPasteboard.general.items.append(["public.utf8-plain-text": text])')}, {}),
    # Class 3: a `/` operator argument must not open a regex that hides code.
    ("bad_p_operator_slash_hides_urlsession", "URLSession", {POLISH: "let xs = [1.0]\nfunc f() { _ = xs.reduce(1.0, /); _ = URLSession.shared } // x\n"}, {}),
    ("bad_p_postfix_bang_slash_hides_urlsession", "URLSession", {POLISH: "let a: Int? = 10; _ = a!/2; _ = URLSession.shared // comment\n"}, {}),
    # Class 4: code outside the scanned folders.
    ("bad_q_unknown_source_dir", "sources", yml("sources: [Mac]", "sources: [Mac, Vendor]"), {}),
    ("bad_q_extra_package", "packages", yml("targets:\n", SHELFWAKE + "  Extra:\n    url: https://example.com/extra.git\n    from: 1.0.0\ntargets:\n"), {}),
    ("valid_q_shelfwake_package", None, yml("targets:\n", SHELFWAKE + "targets:\n"), {}),
    ("valid_q_empty_packages", None, yml("targets:\n", "packages: {}\ntargets:\n"), {}),
    ("bad_q_shelfwake_local_path", "PACKAGE_KEYS", yml("targets:\n", SHELFWAKE + "    path: ../shelfwake\ntargets:\n"), {}),
    ("bad_q_shelfwake_floating_version", "exactVersion", yml("targets:\n", SHELFWAKE.replace("exactVersion: 0.3.0", "from: 0.3.0") + "targets:\n"), {}),
    ("bad_q_top_level_include", "TOP_LEVEL_KEYS", yml("targets:\n", "include: [extra.yml]\ntargets:\n"), {}),
    ("bad_q_dependency_framework", "dependencies", yml("    sources: [Mac]\n", "    sources: [Mac]\n    dependencies: [{framework: Evil.framework}]\n"), {}),
    ("bad_q_dependency_extra_key", "DEPENDENCY_KEYS", yml(
        "    sources: [Mac]\n", "    sources: [Mac]\n    dependencies: [{package: Shelfwake, framework: Evil.framework}]\n"), {}),
    ("bad_q_source_dot", "must be a plain path", yml("sources: [Mac]", 'sources: ["."]'), {}),
    ("bad_q_mac_post_compile_script", "postCompileScripts", yml("    sources: [Mac]\n", "    sources: [Mac]\n    postCompileScripts: [{script: make}]\n"), {}),
    ("bad_q_mac_build_rules", "buildRules", yml("    sources: [Mac]\n", "    sources: [Mac]\n    buildRules: [{fileType: sourcecode.swift, script: make}]\n"), {}),
    ("bad_q_mac_build_tool_plugins", "buildToolPlugins", yml("    sources: [Mac]\n", "    sources: [Mac]\n    buildToolPlugins: [{plugin: Gen, package: Shelfwake}]\n"), {}),
    ("bad_q_scheme_pre_action", "preActions", yml("targets:\n", "schemes:\n  Mac:\n    build:\n      targets: {PromptDictationMac: all}\n      preActions: [{script: make}]\ntargets:\n"), {}),
    ("bad_q_post_gen_command", "postGenCommand", yml("targets:\n", "options:\n  postGenCommand: make\ntargets:\n"), {}),
    ("bad_q_target_scheme_action", "preActions", yml("  PromptDictationMac:\n", "  PromptDictationMac:\n    scheme:\n      preActions: [{script: make}]\n"), {}),
    ("bad_s_nsurl_literal", "remote URL", {POLISH: 'import Foundation\nlet d = try? Data(contentsOf: NSURL(string: "https://example.com/x")! as URL)\n'}, {}),
    ("bad_s_url_init_literal", "remote URL", {POLISH: 'import Foundation\nlet u = URL.init(string: "https://example.com/x")\n'}, {}),
    ("bad_s_stream_to_host", "getStreamsToHost", {POLISH: 'import Foundation\nfunc f() { var i: InputStream?; var o: OutputStream?; Stream.getStreamsToHost(withName: "example.com", port: 80, inputStream: &i, outputStream: &o) }\n'}, {}),
    ("bad_q_fourth_target_pre_build_script", "preBuildScripts", yml("  PromptDictationMobile:\n", (
        "  Extra:\n    type: tool\n    platform: macOS\n    sources: [Mac]\n    preBuildScripts: [{script: make}]\n"
        "  PromptDictationMobile:\n")), {}),
    *[(f"bad_q_native_source_{name}", "non-Swift source", {f"Mac/{name}": "int x;\n"}, {})
      for name in ("Native.m", "Native.mm", "Native.c", "Native.cpp", "Evil.hh", "Evil.metal", "module.modulemap")],
    # Class 5: every writing function in InsertionTarget needs its own transient marker.
    ("bad_r_second_writer_without_transient", "TransientType", {MAC_INS: BASELINE_FILES[MAC_INS] + mac_func(
        '    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)\n    _ = pasteboard.setString("x", forType: .string)\n')}, {}),
    ("bad_r_protocol_method_then_unmarked_property", "TransientType", {MAC_INS: BASELINE_FILES[MAC_INS] + (
        "protocol P { func a() }\nstruct S {\n    let pb: NSPasteboard\n"
        '    var w1: Bool { _ = pb.prepareForNewContents(with: .currentHostOnly); _ = pb.setString("x", forType: .string)\n'
        '        _ = pb.setData(Data(), forType: .init("org.nspasteboard.TransientType")); return true }\n'
        '    var w2: Bool { _ = pb.prepareForNewContents(with: .currentHostOnly); _ = pb.setString("y", forType: .string); return true }\n}\n')}, {}),
    # Class 6: Markdown allow-list ignores case and alternate extensions.
    *[(f"bad_s_untracked_{name}", "allow-list", {}, {name: "# Unlisted\n"}) for name in ("EXTRA.MD", "notes.markdown", "a.mdwn", "b.mdtxt")],
    # Class 7: a generated project must pass the pbxproj path checks.
    ("bad_t_pbxproj_project_dir", "projectDirPath", {"PromptDictation.xcodeproj/project.pbxproj": BAD_PBXPROJ}, {}),
]


# Output a passing row must print.
PASS_NOTES = {"baseline_valid": "skipped generated project"}


def main():
    failures = []
    for name, needle, overrides, extra in CASES:
        result = run_gate(overrides=overrides, extra_untracked=extra)
        combined = f"{result.stdout}\n{result.stderr}".strip()
        if needle is None and result.returncode != 0:
            failures.append(f"{name}: expected pass, got rc={result.returncode}: {combined}")
        elif needle is None and PASS_NOTES.get(name, "") not in combined:
            failures.append(f"{name}: expected {PASS_NOTES[name]!r} in output, got: {combined}")
        elif needle is not None and result.returncode == 0:
            failures.append(f"{name}: expected failure containing {needle!r}, but gate passed")
        elif needle is not None and needle not in combined:
            failures.append(f"{name}: expected {needle!r} in failure output, got: {combined}")
    if failures:
        sys.exit("\n".join(failures))
    print(f"Privacy gate self-tests passed ({len(CASES)} cases)")


if __name__ == "__main__":
    main()
