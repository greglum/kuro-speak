import json
import plistlib
import subprocess
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError

# The privacy gate scans these folders; app code must come only from them, as Swift.
SCANNED_DIRS = ("Shared", "Mac", "iOS", "Keyboard")
SCANNED_DIR_SUFFIXES = {".swift"}  # every file kind allowed in SCANNED_DIRS; the gate scans only Swift
SCANNED_DIR_IGNORED_NAMES = {".DS_Store"}
TOP_LEVEL_KEYS = {"name", "options", "settings", "packages", "targets", "schemes"}
# Target keys that add build steps or unscanned build settings.
FORBIDDEN_TARGET_KEYS = {"configFiles", "preBuildScripts", "postCompileScripts", "postBuildScripts", "buildRules", "buildToolPlugins"}
SHELFWAKE_URL = "https://github.com/greglum/shelfwake.git"
# exactVersion pins Shelfwake so a new tag cannot change a clean build.
PACKAGE_KEYS = {"url", "exactVersion"}
DEPENDENCY_KEYS = {"package", "target", "embed", "product"}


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

    def check_no_setting_override(target_prefix, setting, expected):
        for scope in ("settings", f"{target_prefix}/settings"):
            node, _ = project_value(scope)
            if not isinstance(node, dict):
                continue
            blocks = []
            if isinstance(node.get("base"), dict):
                blocks.append((f"{scope}/base", node["base"]))
            if isinstance(node.get("configs"), dict):
                for cfg_name, cfg_settings in node["configs"].items():
                    if isinstance(cfg_settings, dict):
                        blocks.append((f"{scope}/configs/{cfg_name}", cfg_settings))
            direct = {k: v for k, v in node.items() if k not in ("base", "configs", "groups")}
            if direct:
                blocks.append((scope, direct))
            for blk_prefix, blk in blocks:
                for key, val in blk.items():
                    if key == setting or key.startswith(f"{setting}["):
                        if expected is None:
                            _, line = project_value(f"{blk_prefix}/{key}")
                            fail(yaml_path, line, f"{blk_prefix}/{key} must not be set")
                        if type(val) is not type(expected) or val != expected:
                            _, line = project_value(f"{blk_prefix}/{key}")
                            fail(yaml_path, line, f"{blk_prefix}/{key} must be {expected!r}, found {val!r}")

    def check_pbxproj_paths(pbxproj_path, expected_targets):
        try:
            raw = subprocess.run(
                ["/usr/bin/plutil", "-convert", "json", "-o", "-", str(pbxproj_path)],
                check=True, capture_output=True,
            ).stdout
            pbx = json.loads(raw)
            objs = pbx["objects"]
            if not isinstance(objs, dict):
                fail(pbxproj_path, 1, "invalid project.pbxproj objects table")
        except (OSError, subprocess.CalledProcessError, KeyError, TypeError, json.JSONDecodeError) as error:
            fail(pbxproj_path, 1, f"invalid project.pbxproj: {error}")
        proj = objs.get(pbx.get("rootObject"))
        if not isinstance(proj, dict) or proj.get("isa") != "PBXProject":
            fail(pbxproj_path, 1, "missing rootObject PBXProject object")
        for field in ("projectDirPath", "projectRoot"):
            if proj.get(field, "") != "":
                fail(pbxproj_path, 1, f"PBXProject {field} must be empty, found {proj.get(field)!r}")
        proj_cfg_list = objs.get(proj.get("buildConfigurationList"))
        if not isinstance(proj_cfg_list, dict) or not isinstance(proj_cfg_list.get("buildConfigurations"), list) or not proj_cfg_list["buildConfigurations"]:
            fail(pbxproj_path, 1, "PBXProject has no build configurations")
        for cid in proj_cfg_list["buildConfigurations"]:
            cfg = objs.get(cid)
            if not isinstance(cfg, dict):
                fail(pbxproj_path, 1, f"missing project configuration {cid}")
            if cfg.get("baseConfigurationReference") is not None:
                fail(pbxproj_path, 1, f"project configuration {cfg.get('name')} must not use baseConfigurationReference")
            for k in cfg.get("buildSettings", {}):
                if k in ("INFOPLIST_FILE", "CODE_SIGN_ENTITLEMENTS", "SRCROOT", "PROJECT_DIR") or k.startswith(("INFOPLIST_FILE[", "CODE_SIGN_ENTITLEMENTS[", "SRCROOT[", "PROJECT_DIR[")):
                    fail(pbxproj_path, 1, f"project configuration {cfg.get('name')} must not override {k}")
        target_ids = proj.get("targets")
        if not isinstance(target_ids, list):
            fail(pbxproj_path, 1, "PBXProject.targets must be a list")
        targets = {}
        seen_names = set()
        for tid in target_ids:
            obj = objs.get(tid)
            if not isinstance(obj, dict):
                fail(pbxproj_path, 1, f"missing target object {tid}")
            name = obj.get("name")
            if not isinstance(name, str) or not name:
                fail(pbxproj_path, 1, f"target {tid} missing name")
            if name in seen_names:
                fail(pbxproj_path, 1, f"duplicate target name {name!r} in PBXProject.targets")
            seen_names.add(name)
            if obj.get("isa") == "PBXNativeTarget":
                targets[name] = obj
            elif name in expected_targets:
                fail(pbxproj_path, 1, f"expected PBXNativeTarget for {name}, found {obj.get('isa')!r}")
        for t_name, expected in expected_targets.items():
            if t_name not in targets:
                fail(pbxproj_path, 1, f"missing native target {t_name}")
            cfg_list = objs.get(targets[t_name].get("buildConfigurationList"))
            cids = cfg_list.get("buildConfigurations") if isinstance(cfg_list, dict) else None
            if not isinstance(cids, list) or not cids:
                fail(pbxproj_path, 1, f"{t_name} has no build configurations")
            for cid in cids:
                cfg = objs.get(cid)
                if not isinstance(cfg, dict):
                    fail(pbxproj_path, 1, f"{t_name} missing configuration {cid}")
                cfg_name = cfg.get("name", cid)
                if cfg.get("baseConfigurationReference") is not None:
                    fail(pbxproj_path, 1, f"{t_name} {cfg_name} must not use baseConfigurationReference")
                bs = cfg.get("buildSettings", {})
                for k in bs:
                    if k in ("SRCROOT", "PROJECT_DIR") or k.startswith(("SRCROOT[", "PROJECT_DIR[")):
                        fail(pbxproj_path, 1, f"{t_name} {cfg_name} must not set {k}")
                for setting, want in expected.items():
                    if bs.get(setting) != want:
                        fail(pbxproj_path, 1, f"{t_name} {cfg_name} {setting} must be {want!r}, found {bs.get(setting)!r}")
                    for k, v in bs.items():
                        if k.startswith(f"{setting}[") and v != want:
                            fail(pbxproj_path, 1, f"{t_name} {cfg_name} {k} must be {want!r}, found {v!r}")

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
        if "$" in value or value != value.strip() or path.is_absolute() or ".." in path.parts or path.as_posix() != value:
            fail(yaml_path, line, f"{key} must be a literal relative path without variables, found {value!r}")
        return path

    if not isinstance(project, dict):
        fail(yaml_path, 1, "project.yml must be a mapping")
    for key in project:
        if key not in TOP_LEVEL_KEYS:
            fail(yaml_path, project_value(key)[1], f"top-level key {key!r} is not allowed; allowed keys are {sorted(TOP_LEVEL_KEYS)} (TOP_LEVEL_KEYS in scripts/check_project_config.py)")
    packages, line = project_value("packages")
    shelfwake = packages.get("Shelfwake") if isinstance(packages, dict) else None
    if packages is not None and (
        not isinstance(packages, dict) or not set(packages) <= {"Shelfwake"}
        or ("Shelfwake" in packages and (
            not isinstance(shelfwake, dict) or shelfwake.get("url") != SHELFWAKE_URL or not set(shelfwake) <= PACKAGE_KEYS))
    ):
        fail(yaml_path, line, f"packages must contain only Shelfwake from {SHELFWAKE_URL} with keys {sorted(PACKAGE_KEYS)} (PACKAGE_KEYS in scripts/check_project_config.py)")
    if isinstance(shelfwake, dict) and "exactVersion" not in shelfwake:
        fail(yaml_path, line, "packages/Shelfwake must pin a release with exactVersion")
    # Scheme actions (top-level or per target) and generator commands run scripts too.
    for path in sorted(key_lines):
        if path.rsplit("/", 1)[-1] in ("preActions", "postActions", "preGenCommand", "postGenCommand"):
            fail(yaml_path, key_lines[path], f"{path} is not allowed: scheme actions and generator commands run unscanned scripts")
    targets, line = project_value("targets")
    if not isinstance(targets, dict):
        fail(yaml_path, line, "targets must be a mapping")
    for name, target in targets.items():
        if not isinstance(target, dict):
            fail(yaml_path, project_value(f"targets/{name}")[1], f"targets/{name} must be a mapping")
        for key in sorted(FORBIDDEN_TARGET_KEYS & set(target)):
            fail(yaml_path, project_value(f"targets/{name}/{key}")[1], f"targets/{name}/{key} is not allowed: it adds unscanned build steps or settings")
        sources, line = project_value(f"targets/{name}/sources")
        for source in sources if isinstance(sources, list) else [sources]:
            path = Path(source) if type(source) is str else None
            if path is None or "$" in source or path.is_absolute() or ".." in path.parts or path.as_posix() != source or not path.parts or path.parts[0] not in SCANNED_DIRS:
                fail(yaml_path, line, f"targets/{name}/sources entry {source!r} must be a plain path under {', '.join(SCANNED_DIRS)}")
        deps, line = project_value(f"targets/{name}/dependencies")
        for dep in deps if isinstance(deps, list) else [] if deps is None else [deps]:
            if (not isinstance(dep, dict) or not set(dep) <= DEPENDENCY_KEYS or {"package", "target"} <= set(dep)
                    or ("product" in dep and dep != {"package": "Shelfwake", "product": "Kuroform"})
                    or not (dep.get("package") == "Shelfwake" or dep.get("target") in targets)):
                fail(yaml_path, line, f"targets/{name}/dependencies entry {dep!r} must be package Shelfwake or a project target, with keys {sorted(DEPENDENCY_KEYS)} (DEPENDENCY_KEYS in scripts/check_project_config.py)")
    for rel_dir in SCANNED_DIRS:
        for path in sorted(Path(rel_dir).rglob("*")):
            if path.is_file() and path.suffix not in SCANNED_DIR_SUFFIXES and path.name not in SCANNED_DIR_IGNORED_NAMES:
                fail(path, 1, f"non-Swift source is not scanned by the privacy gate; {rel_dir}/ may hold only {sorted(SCANNED_DIR_SUFFIXES)} files (SCANNED_DIR_SUFFIXES in scripts/check_project_config.py)")

    pbxproj_path = Path("PromptDictation.xcodeproj/project.pbxproj")
    require_generated = pbxproj_path.is_file()
    if not require_generated:
        print(f"note: {pbxproj_path} not found; skipped generated project and plist checks (run xcodegen to check them)")
    info_paths = {}
    pbx_expected = {}
    for target in ("Mobile", "Keyboard"):
        prefix = f"targets/PromptDictation{target}"
        ent_path = project_relpath(f"{prefix}/entitlements/path")
        info_path = project_relpath(f"{prefix}/info/path")
        info_paths[target] = info_path
        check_no_setting_override(prefix, "CODE_SIGN_ENTITLEMENTS", ent_path.as_posix())
        check_no_setting_override(prefix, "INFOPLIST_FILE", info_path.as_posix())
        for forbidden in ("SRCROOT", "PROJECT_DIR"):
            check_no_setting_override(prefix, forbidden, None)
        pbx_expected[f"PromptDictation{target}"] = {
            "CODE_SIGN_ENTITLEMENTS": ent_path.as_posix(),
            "INFOPLIST_FILE": info_path.as_posix(),
        }
        check_project(f"{prefix}/entitlements/properties/{group_key}", [group])
        for key, value in version_values.items():
            check_project(f"{prefix}/info/properties/{key}", value)

    pbx_expected["PromptDictationKeyboard"]["APPLICATION_EXTENSION_API_ONLY"] = "YES"
    pbx_expected["PromptDictationMac"] = {"GENERATE_INFOPLIST_FILE": "YES"}
    if require_generated:
        check_pbxproj_paths(pbxproj_path, pbx_expected)

    for target in ("Mobile", "Keyboard"):
        check_plist(Path(pbx_expected[f"PromptDictation{target}"]["CODE_SIGN_ENTITLEMENTS"]), {group_key: [group]}, required=require_generated)
        check_plist(info_paths[target], version_values, required=require_generated)

    check_project("targets/PromptDictationMac/settings/base/GENERATE_INFOPLIST_FILE", True)
    check_no_setting_override("targets/PromptDictationMac", "GENERATE_INFOPLIST_FILE", True)
    for forbidden in ("SRCROOT", "PROJECT_DIR"):
        check_no_setting_override("targets/PromptDictationMac", forbidden, None)
    check_project("targets/PromptDictationKeyboard/settings/base/APPLICATION_EXTENSION_API_ONLY", True)
    check_no_setting_override("targets/PromptDictationKeyboard", "APPLICATION_EXTENSION_API_ONLY", True)
    keyboard_extension = {
        "NSExtension/NSExtensionPointIdentifier": "com.apple.keyboard-service",
        "NSExtension/NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).DictationKeyboard",
        "NSExtension/NSExtensionAttributes/RequestsOpenAccess": True,
    }
    for key, value in keyboard_extension.items():
        check_project(f"targets/PromptDictationKeyboard/info/properties/{key}", value)
    check_plist(info_paths["Keyboard"], keyboard_extension, required=require_generated)
