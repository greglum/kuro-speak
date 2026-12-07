import json
import plistlib
import subprocess
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError


def check(group, fail):
    # Use macOS's YAML parser for values and key locations.
    yaml_path = "project.yml"
    parsed = subprocess.run(["/usr/bin/ruby", "-rpsych", "-rjson", "-e", '''
def key_lines(node, prefix, lines)
  return unless node.is_a?(Psych::Nodes::Mapping)
  node.children.each_slice(2) do |key, value|
    path = prefix + key.value
    lines[path] = key.start_line + 1
    key_lines(value, path + "/", lines)
  end
end

path = ARGV.fetch(0)
begin
  source = File.read(path)
  project = Psych.safe_load(source)
  lines = {}
  key_lines(Psych.parse(source).root, "", lines) if project
  puts JSON.generate([project, lines])
rescue Psych::SyntaxError => error
  abort "#{path}:#{error.line}: #{error.problem}"
rescue Psych::Exception, SystemCallError => error
  abort "#{path}:1: #{error.message}"
end
''', yaml_path], capture_output=True, text=True)
    if parsed.returncode:
        sys.exit(parsed.stderr.strip())
    project, key_lines = json.loads(parsed.stdout)

    def project_value(path):
        value, line, prefix = project, 1, ""
        for key in path.split("/"):
            prefix += key
            line = key_lines.get(prefix, line)
            value = value.get(key) if isinstance(value, dict) else None
            prefix += "/"
        return value, line

    def check_project(path, expected):
        value, line = project_value(path)
        if type(value) is not type(expected) or value != expected:
            fail(yaml_path, line, f"{path} must be {expected!r}, found {value!r}")

    def check_no_config_override(target_prefix, setting, expected):
        configs, _ = project_value(f"{target_prefix}/settings/configs")
        if not isinstance(configs, dict):
            return
        for config_name, settings in configs.items():
            if isinstance(settings, dict) and setting in settings:
                val = settings[setting]
                _, line = project_value(f"{target_prefix}/settings/configs/{config_name}/{setting}")
                if type(val) is not type(expected) or val != expected:
                    fail(yaml_path, line, f"{target_prefix}/settings/configs/{config_name}/{setting} must be {expected!r}, found {val!r}")

    def check_plist(path, expected, required=False):
        if not path.exists():
            if required:
                fail(path, 1, "missing generated plist or entitlements file")
            return
        try:
            data = path.read_bytes()
            plist = plistlib.loads(data)
        except (OSError, plistlib.InvalidFileException, ValueError, ExpatError) as error:
            fail(path, getattr(error, "lineno", 1), f"invalid plist: {error}")
        for key, value in expected.items():
            actual = plist
            for part in key.split("/"):
                actual = actual.get(part) if isinstance(actual, dict) else None
            if type(actual) is not type(value) or actual != value:
                leaf = key.split("/")[-1]
                key_offset = data.find(f"<key>{leaf}</key>".encode())
                line = data.count(b"\n", 0, key_offset) + 1 if key_offset >= 0 else 1
                fail(path, line, f"{key} must be {value!r}, found {actual!r}")

    group_key = "com.apple.security.application-groups"
    versions = {"CFBundleShortVersionString": "MARKETING_VERSION", "CFBundleVersion": "CURRENT_PROJECT_VERSION"}
    for key in versions.values():
        value, line = project_value(f"settings/base/{key}")
        if type(value) not in (str, int, float) or not str(value).strip():
            fail(yaml_path, line, f"settings/base/{key} must define a version")
    version_values = {key: f"$({setting})" for key, setting in versions.items()}

    def project_relpath(key):
        value, line = project_value(key)
        if type(value) is not str or not value.strip():
            fail(yaml_path, line, f"{key} must define a path")
        path = Path(value)
        if "$" in value or value != value.strip() or path.is_absolute() or ".." in path.parts:
            fail(yaml_path, line, f"{key} must be a literal relative path without variables, found {value!r}")
        return path

    require_generated = Path("PromptDictation.xcodeproj/project.pbxproj").is_file()
    info_paths = {}
    for target in ("Mobile", "Keyboard"):
        prefix = f"targets/PromptDictation{target}"
        ent_path = project_relpath(f"{prefix}/entitlements/path")
        info_path = project_relpath(f"{prefix}/info/path")
        info_paths[target] = info_path
        check_project(f"{prefix}/entitlements/properties/{group_key}", [group])
        for key, value in version_values.items():
            check_project(f"{prefix}/info/properties/{key}", value)
        check_plist(ent_path, {group_key: [group]}, required=require_generated)
        check_plist(info_path, version_values, required=require_generated)

    check_project("targets/PromptDictationMac/settings/base/GENERATE_INFOPLIST_FILE", True)
    check_no_config_override("targets/PromptDictationMac", "GENERATE_INFOPLIST_FILE", True)
    check_project("targets/PromptDictationKeyboard/settings/base/APPLICATION_EXTENSION_API_ONLY", True)
    check_no_config_override("targets/PromptDictationKeyboard", "APPLICATION_EXTENSION_API_ONLY", True)
    keyboard_extension = {
        "NSExtension/NSExtensionPointIdentifier": "com.apple.keyboard-service",
        "NSExtension/NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).DictationKeyboard",
        "NSExtension/NSExtensionAttributes/RequestsOpenAccess": True,
    }
    for key, value in keyboard_extension.items():
        check_project(f"targets/PromptDictationKeyboard/info/properties/{key}", value)
    check_plist(info_paths["Keyboard"], keyboard_extension, required=require_generated)
