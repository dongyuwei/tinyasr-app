#!/usr/bin/env python3
"""Generates tinyasr-app.xcodeproj/project.pbxproj.

Three targets share the Core/ sources:
  TinyAsrApp       menu bar app (App/ + Core/)
  tinyasr          command line transcription tool (CLI/ + Core/)
  TinyAsrAppTests  logic test bundle (Tests/ + Core/)

Run from anywhere: python3 scripts/gen-xcodeproj.py > /tmp/project.pbxproj
"""

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

DIRS = ("Core", "App", "CLI", "Tests")
APP_NAME = "TinyAsrApp"
CLI_NAME = "tinyasr"
TESTS_NAME = "TinyAsrAppTests"
APP_BUNDLE_ID = "com.tinyasr.app.TinyAsrApp"
TESTS_BUNDLE_ID = "com.tinyasr.app.tests"
BUNDLED_MODELS = ("zh.tzf", "en-es-it-pt.tzf", "silero_vad.onnx")

FILE_TYPES = {".h": "sourcecode.c.h", ".m": "sourcecode.c.objc", ".mm": "sourcecode.cpp.objcpp", ".plist": "text.plist.xml"}
TARGET_NAMES = {"app": APP_NAME, "cli": CLI_NAME, "tests": TESTS_NAME}

_counter = [0]


def oid(prefix):
    _counter[0] += 1
    return "%s%018X" % (prefix, _counter[0])


class File:
    def __init__(self, path, group):
        self.path = path
        self.name = os.path.basename(path)
        self.group = group
        self.ref = oid("FR")
        self.builds = {}  # target key -> build file id

    @property
    def type(self):
        return FILE_TYPES.get(os.path.splitext(self.path)[1], "text")


def collect(directory, extensions):
    full = os.path.join(ROOT, directory)
    if not os.path.isdir(full):
        return []
    return sorted(n for n in os.listdir(full) if os.path.splitext(n)[1] in extensions)


def main():
    core = [File(f"Core/{n}", "Core") for n in collect("Core", (".m", ".mm", ".h"))]
    app = [File(f"App/{n}", "App") for n in collect("App", (".m",))] + [File("App/Info.plist", "App")]
    cli = [File(f"CLI/{n}", "CLI") for n in collect("CLI", (".m",))]
    tests = [File(f"Tests/{n}", "Tests") for n in collect("Tests", (".m", ".mm"))] + [File("Tests/Info.plist", "Tests")]
    files = core + app + cli + tests

    frameworks = ["Cocoa.framework", "AVFoundation.framework"]
    fw = {name: (oid("FW"), oid("FB")) for name in frameworks + ["XCTest.framework"]}

    targets = [
        ("app", APP_NAME, "com.apple.product-type.application"),
        ("cli", CLI_NAME, "com.apple.product-type.tool"),
        ("tests", TESTS_NAME, "com.apple.product-type.bundle.unit-test"),
    ]
    global products_global
    products_global = {
        "app": (oid("PR"), f"{APP_NAME}.app", "wrapper.application"),
        "cli": (oid("PR"), CLI_NAME, '"compiled.mach-o.executable"'),
        "tests": (oid("PR"), f"{TESTS_NAME}.xctest", "wrapper.cfbundle"),
    }

    def implementations(items):
        return [f for f in items if f.path.endswith((".m", ".mm"))]

    target_sources = {
        "app": implementations(core) + implementations(app),
        "cli": implementations(core) + implementations(cli),
        # The suite exercises the app glue (menu bar delegate, HUD, hotkey monitor) too.
        "tests": implementations(core) + implementations(app) + implementations(tests),
    }
    for key, items in target_sources.items():
        for f in items:
            f.builds[key] = oid("BF")

    out = []
    w = out.append

    import re as _re

    _safe = _re.compile(r"^[A-Za-z0-9_.]+$|^(YES|NO)$")

    def plist_value(value):
        # NeXT-style plists only accept bare tokens for identifiers/numbers; everything else needs quotes.
        return value if _safe.match(value) else '"%s"' % value

    def settings_block(settings):
        w("\t\t\tbuildSettings = {")
        for key, value in settings:
            if isinstance(value, (list, tuple)):
                w(f"\t\t\t\t{key} = (")
                for item in value:
                    w(f"\t\t\t\t\t{plist_value(item)},")
                w("\t\t\t\t);")
            else:
                w(f"\t\t\t\t{key} = {plist_value(value)};")
        w("\t\t\t};")

    w("// !$*UTF8*$!")
    w("{")
    w("\tarchiveVersion = 1;")
    w("\tclasses = {")
    w("\t};")
    w("\tobjectVersion = 56;")
    w("\tobjects = {")
    w("")

    # ---------------------------------------------------------------- PBXBuildFile
    w("/* Begin PBXBuildFile section */")
    lines = []
    for f in files:
        for key, build_id in f.builds.items():
            lines.append(f"\t\t{build_id} /* {f.name} in Sources */ = "
                         f"{{isa = PBXBuildFile; fileRef = {f.ref} /* {f.name} */; }};")
    for name, (_, build_id) in fw.items():
        lines.append(f"\t\t{build_id} /* {name} in Frameworks */ = "
                     f"{{isa = PBXBuildFile; fileRef = {fw[name][0]} /* {name} */; }};")
    out.extend(sorted(lines))
    w("/* End PBXBuildFile section */")
    w("")

    # ----------------------------------------------------------- PBXFileReference
    w("/* Begin PBXFileReference section */")
    lines = []
    for f in files:
        # The group already carries the directory, so file references use bare file names.
        lines.append(f"\t\t{f.ref} /* {f.name} */ = {{isa = PBXFileReference; lastKnownFileType = {f.type}; "
                     f'path = "{f.name}"; sourceTree = "<group>"; }};')
    for name, (ref, _) in fw.items():
        path = ("Platforms/MacOSX.platform/Developer/Library/Frameworks/XCTest.framework"
                if name == "XCTest.framework" else f"System/Library/Frameworks/{name}")
        lines.append(f"\t\t{ref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; "
                     f'name = {name}; path = "{path}"; sourceTree = DEVELOPER_DIR; }};')
    for key in products_global:
        ref, name, ftype = products_global[key]
        lines.append(f"\t\t{ref} /* {name} */ = {{isa = PBXFileReference; explicitFileType = {ftype}; "
                     f"includeInIndex = 0; path = {name}; sourceTree = BUILT_PRODUCTS_DIR; }};")
    out.extend(sorted(lines))
    w("/* End PBXFileReference section */")
    w("")

    # ---------------------------------------------------- PBXFrameworksBuildPhase
    w("/* Begin PBXFrameworksBuildPhase section */")
    fw_phases = {}
    for key, _, _ in targets:
        phase = oid("PH")
        fw_phases[key] = phase
        names = list(frameworks) + (["XCTest.framework"] if key == "tests" else [])
        w(f"\t\t{phase} /* Frameworks */ = {{")
        w("\t\t\tisa = PBXFrameworksBuildPhase;")
        w("\t\t\tbuildActionMask = 2147483647;")
        w("\t\t\tfiles = (")
        for name in sorted(names):
            w(f"\t\t\t\t{fw[name][1]} /* {name} in Frameworks */,")
        w("\t\t\t);")
        w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        w("\t\t};")
    w("/* End PBXFrameworksBuildPhase section */")
    w("")

    # ------------------------------------------------------------------ PBXGroup
    w("/* Begin PBXGroup section */")
    groups = {"main": oid("GP"), "products": oid("GP"), "frameworks": oid("GP")}
    for d in DIRS:
        groups[d] = oid("GP")
    group_files = {"Core": core, "App": app, "CLI": cli, "Tests": tests}

    w(f"\t\t{groups['main']} = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    for d in DIRS:
        w(f"\t\t\t\t{groups[d]} /* {d} */,")
    w(f"\t\t\t\t{groups['frameworks']} /* Frameworks */,")
    w(f"\t\t\t\t{groups['products']} /* Products */,")
    w("\t\t\t);")
    w('\t\t\tsourceTree = "<group>";')
    w("\t\t};")
    for d in DIRS:
        w(f"\t\t{groups[d]} /* {d} */ = {{")
        w("\t\t\tisa = PBXGroup;")
        w("\t\t\tchildren = (")
        for f in group_files[d]:
            w(f"\t\t\t\t{f.ref} /* {f.name} */,")
        w("\t\t\t);")
        w(f'\t\t\tpath = "{d}";')
        w('\t\t\tsourceTree = "<group>";')
        w("\t\t};")
    w(f"\t\t{groups['frameworks']} /* Frameworks */ = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    for name in sorted(fw):
        w(f"\t\t\t\t{fw[name][0]} /* {name} */,")
    w("\t\t\t);")
    w("\t\t\tname = Frameworks;")
    w('\t\t\tsourceTree = "<group>";')
    w("\t\t};")
    w(f"\t\t{groups['products']} /* Products */ = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    for key in products_global:
        w(f"\t\t\t\t{products_global[key][0]} /* {products_global[key][1]} */,")
    w("\t\t\t);")
    w("\t\t\tname = Products;")
    w('\t\t\tsourceTree = "<group>";')
    w("\t\t};")
    w("/* End PBXGroup section */")
    w("")

    # ---------------------------------------------------------- PBXNativeTarget
    w("/* Begin PBXNativeTarget section */")
    target_ids, sources_phases, resources_phases, config_lists = {}, {}, {}, {}
    script_phase_id = oid("PH")
    for key, name, product_type in targets:
        target_ids[key] = oid("TG")
        sources_phases[key] = oid("PH")
        resources_phases[key] = oid("PH")
        config_lists[key] = oid("CL")

    for key, name, product_type in targets:
        phases = ([script_phase_id] if key == "app" else []) + [sources_phases[key], fw_phases[key], resources_phases[key]]

        w(f"\t\t{target_ids[key]} /* {name} */ = {{")
        w("\t\t\tisa = PBXNativeTarget;")
        w(f"\t\t\tbuildConfigurationList = {config_lists[key]} /* Build configuration list for PBXNativeTarget \"{name}\" */;")
        w("\t\t\tbuildPhases = (")
        for phase in phases:
            w(f"\t\t\t\t{phase} /* {name} */,")
        w("\t\t\t);")
        w("\t\t\tbuildRules = (")
        w("\t\t\t);")
        w("\t\t\tdependencies = (")
        w("\t\t\t);")
        w(f"\t\t\tname = {name};")
        w(f"\t\t\tproductName = {name};")
        w(f"\t\t\tproductReference = {products_global[key][0]} /* {products_global[key][1]} */;")
        w(f"\t\t\tproductType = \"{product_type}\";")
        w("\t\t};")
    w("/* End PBXNativeTarget section */")
    w("")

    # --------------------------------------------------------------- PBXProject
    project_id = oid("PJ")
    project_config_list = oid("CL")
    w("/* Begin PBXProject section */")
    w(f"\t\t{project_id} /* Project object */ = {{")
    w("\t\t\tisa = PBXProject;")
    w("\t\t\tattributes = {")
    w("\t\t\t\tLastUpgradeCheck = 1600;")
    w("\t\t\t\tTargetAttributes = {")
    w(f"\t\t\t\t\t{target_ids['app']} = {{")
    w("\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;")
    w("\t\t\t\t\t};")
    w("\t\t\t\t};")
    w("\t\t\t};")
    w(f"\t\t\tbuildConfigurationList = {project_config_list} /* Build configuration list for PBXProject \"tinyasr-app\" */;")
    w('\t\t\tcompatibilityVersion = "Xcode 14.0";')
    w("\t\t\tdevelopmentRegion = en;")
    w("\t\t\thasScannedForEncodings = 0;")
    w("\t\t\tknownRegions = (")
    w("\t\t\t\ten,")
    w("\t\t\t\tBase,")
    w("\t\t\t);")
    w(f"\t\t\tmainGroup = {groups['main']};")
    w(f"\t\t\tproductRefGroup = {groups['products']} /* Products */;")
    w('\t\t\tprojectDirPath = "";')
    w('\t\t\tprojectRoot = "";')
    w("\t\t\ttargets = (")
    for key, name, _ in targets:
        w(f"\t\t\t\t{target_ids[key]} /* {name} */,")
    w("\t\t\t);")
    w("\t\t};")
    w("/* End PBXProject section */")
    w("")

    # ------------------------------------------------- PBXResourcesBuildPhase
    w("/* Begin PBXResourcesBuildPhase section */")
    for key, _, _ in targets:
        w(f"\t\t{resources_phases[key]} /* Resources */ = {{")
        w("\t\t\tisa = PBXResourcesBuildPhase;")
        w("\t\t\tbuildActionMask = 2147483647;")
        w("\t\t\tfiles = (")
        w("\t\t\t);")
        w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        w("\t\t};")
    w("/* End PBXResourcesBuildPhase section */")
    w("")

    # ------------------------------------------------- PBXShellScriptBuildPhase
    w("/* Begin PBXShellScriptBuildPhase section */")
    w(f"\t\t{script_phase_id} /* Bundle built-in ASR models */ = {{")
    w("\t\t\tisa = PBXShellScriptBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tfiles = (")
    w("\t\t\t);")
    w("\t\t\tinputPaths = (")
    for model in BUNDLED_MODELS:
        w(f"\t\t\t\t\"$(SRCROOT)/tinyasr/models-unpacked/{model}\",")
    w("\t\t\t);")
    w("\t\t\toutputPaths = (")
    for model in BUNDLED_MODELS:
        w(f"\t\t\t\t\"$(TARGET_BUILD_DIR)/$(WRAPPER_NAME)/Contents/Resources/asr/{model}\",")
    w("\t\t\t);")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t\tshellPath = /bin/bash;")
    # NeXT-style plists forbid multi-line quoted strings: emit one escaped line.
    script_lines = [
        "set -euo pipefail",
        'SRC="${SRCROOT}/tinyasr/models-unpacked"',
        'DEST="${TARGET_BUILD_DIR}/${WRAPPER_NAME}/Contents/Resources/asr"',
        "for model in %s; do" % " ".join(BUNDLED_MODELS),
        '    if [ ! -f "${SRC}/${model}" ]; then',
        '        echo "error: ${SRC}/${model} missing - run: bash scripts/fetch-asr-models.sh all" >&2',
        "        exit 1",
        "    fi",
        "done",
        'mkdir -p "${DEST}"',
        "for model in %s; do" % " ".join(BUNDLED_MODELS),
        '    src_size=$(stat -f%z "${SRC}/${model}")',
        '    dst_size=0',
        '    if [ -f "${DEST}/${model}" ]; then',
        '        dst_size=$(stat -f%z "${DEST}/${model}")',
        "    fi",
        '    if [ "${src_size}" != "${dst_size}" ]; then',
        '        echo "Bundling ${model}"',
        '        cp "${SRC}/${model}" "${DEST}/${model}"',
        "    fi",
        "done",
    ]
    escaped = "\\n".join(line.replace("\\", "\\\\").replace('"', '\\"') for line in script_lines)
    w(f"\t\t\tshellScript = \"{escaped}\";")
    w("\t\t};")
    w("/* End PBXShellScriptBuildPhase section */")
    w("")

    # -------------------------------------------------- PBXSourcesBuildPhase
    w("/* Begin PBXSourcesBuildPhase section */")
    for key, _, _ in targets:
        w(f"\t\t{sources_phases[key]} /* Sources */ = {{")
        w("\t\t\tisa = PBXSourcesBuildPhase;")
        w("\t\t\tbuildActionMask = 2147483647;")
        w("\t\t\tfiles = (")
        entries = sorted((f.name, f.builds[key], f.ref) for f in files if key in f.builds)
        for name, build_id, _ in entries:
            w(f"\t\t\t\t{build_id} /* {name} in Sources */,")
        w("\t\t\t);")
        w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        w("\t\t};")
    w("/* End PBXSourcesBuildPhase section */")
    w("")

    # ------------------------------------------------------ XCBuildConfiguration
    w("/* Begin XCBuildConfiguration section */")
    common = [
        ("ALWAYS_SEARCH_USER_PATHS", "NO"),
        ("CLANG_CXX_LANGUAGE_STANDARD", "gnu++17"),
        ("CLANG_CXX_LIBRARY", "libc++"),
        ("CLANG_ENABLE_MODULES", "YES"),
        ("CLANG_ENABLE_OBJC_ARC", "YES"),
        ("CLANG_ENABLE_OBJC_WEAK", "YES"),
        ("COPY_PHASE_STRIP", "NO"),
        ("ENABLE_STRICT_OBJC_MSGSEND", "YES"),
        ("GCC_C_LANGUAGE_STANDARD", "gnu11"),
        ("GCC_NO_COMMON_BLOCKS", "YES"),
        ("HEADER_SEARCH_PATHS", ['$(inherited)', '$(SRCROOT)/Core', '$(SRCROOT)/App', '$(SRCROOT)/Tests', '$(SRCROOT)/tinyasr/dist/include']),
        ("LIBRARY_SEARCH_PATHS", ['$(inherited)', '$(SRCROOT)/tinyasr/dist/lib']),
        ("OTHER_LDFLAGS", ['$(inherited)', '-lz', '-ltinyasr']),
        ("SDKROOT", "macosx"),
    ]

    project_config_ids = {}
    for config_name in ("Debug", "Release"):
        cid = oid("CF")
        project_config_ids[config_name] = cid
        settings = list(common) + [
            ("CODE_SIGN_IDENTITY", "-"),
            ("CODE_SIGN_STYLE", "Manual"),
            ("ENABLE_TESTABILITY", "YES" if config_name == "Debug" else "NO"),
            ("GCC_OPTIMIZATION_LEVEL", "0" if config_name == "Debug" else "s"),
            ("GCC_PREPROCESSOR_DEFINITIONS", ['DEBUG=1', '$(inherited)'] if config_name == "Debug" else ['$(inherited)']),
            ("MTL_ENABLE_DEBUG_INFO", "INCLUDE_SOURCE" if config_name == "Debug" else "NO"),
            ("ONLY_ACTIVE_ARCH", "YES" if config_name == "Debug" else "NO"),
        ]
        w(f"\t\t{cid} /* {config_name} */ = {{")
        w("\t\t\tisa = XCBuildConfiguration;")
        settings_block(settings)
        w(f"\t\t\tname = {config_name};")
        w("\t\t};")

    target_config_ids = {key: {} for key, _, _ in targets}
    for key, name, _ in targets:
        for config_name in ("Debug", "Release"):
            cid = oid("CF")
            target_config_ids[key][config_name] = cid
            settings = [
                ("PRODUCT_BUNDLE_IDENTIFIER", TESTS_BUNDLE_ID if key == "tests" else APP_BUNDLE_ID),
                ("PRODUCT_NAME", "$(TARGET_NAME)" if key == "tests" else name),
            ]
            if key == "app":
                settings += [
                    ("INFOPLIST_FILE", "App/Info.plist"),
                    ("LD_RUNPATH_SEARCH_PATHS", ["$(inherited)", "@executable_path/../Frameworks"]),
                    ("WRAPPER_EXTENSION", "app"),
                ]
            elif key == "tests":
                settings += [
                    ("INFOPLIST_FILE", "Tests/Info.plist"),
                    ("LD_RUNPATH_SEARCH_PATHS", ["$(inherited)", "@loader_path/../Frameworks", "@executable_path/../Frameworks"]),
                ]
            w(f"\t\t{cid} /* {config_name} */ = {{")
            w("\t\t\tisa = XCBuildConfiguration;")
            settings_block(settings)
            w(f"\t\t\tname = {config_name};")
            w("\t\t};")
    w("/* End XCBuildConfiguration section */")
    w("")

    # ------------------------------------------------------ XCConfigurationList
    w("/* Begin XCConfigurationList section */")

    def config_list(list_id, comment, entries):
        w(f"\t\t{list_id} /* Build configuration list for {comment} */ = {{")
        w("\t\t\tisa = XCConfigurationList;")
        w("\t\t\tbuildConfigurations = (")
        for cid, name in entries:
            w(f"\t\t\t\t{cid} /* {name} */,")
        w("\t\t\t);")
        w("\t\t\tdefaultConfigurationIsVisible = 0;")
        w("\t\t\tdefaultConfigurationName = Release;")
        w("\t\t};")

    config_list(project_config_list, 'PBXProject "tinyasr-app"',
                [(project_config_ids["Debug"], "Debug"), (project_config_ids["Release"], "Release")])
    for key, name, _ in targets:
        config_list(config_lists[key], f'PBXNativeTarget "{name}"',
                    [(target_config_ids[key]["Debug"], "Debug"), (target_config_ids[key]["Release"], "Release")])
    w("/* End XCConfigurationList section */")
    w("")

    w("\t};")
    w(f"\trootObject = {project_id} /* Project object */;")
    w("}")

    project_path = os.path.join(ROOT, "tinyasr-app.xcodeproj", "project.pbxproj")
    with open(project_path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(out) + "\n")
    global target_ids_global
    target_ids_global = target_ids
    write_scheme_file(APP_NAME, "app", "tests")
    write_scheme_file(TESTS_NAME, "tests", "tests")
    write_scheme_file(CLI_NAME, "cli")
    print(f"wrote {os.path.relpath(project_path, ROOT)}")


SCHEME_TEMPLATE = """<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.3">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
{build_entries}
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
{testables}
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES">
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""

SCHEME_BUILD_ENTRY = """         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target}"
               BuildableName = "{product}"
               BlueprintName = "{name}"
               ReferencedContainer = "container:tinyasr-app.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>"""

SCHEME_TESTABLE = """         <TestableReference
            skipped = "NO">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target}"
               BuildableName = "{product}"
               BlueprintName = "{name}"
               ReferencedContainer = "container:tinyasr-app.xcodeproj">
            </BuildableReference>
         </TestableReference>"""


def write_scheme_file(scheme_name, build_target_key, test_target_key=None):
    """Writes one shared scheme; -derivedDataPath needs a scheme, so every target gets one."""
    scheme_dir = os.path.join(ROOT, "tinyasr-app.xcodeproj", "xcshareddata", "xcschemes")
    os.makedirs(scheme_dir, exist_ok=True)
    app_target_id = target_ids_global[build_target_key]
    entries = [SCHEME_BUILD_ENTRY.format(
        target=app_target_id,
        product=products_global[build_target_key][1],
        name=TARGET_NAMES[build_target_key],
    )]
    testables = ""
    if test_target_key:
        testables = SCHEME_TESTABLE.format(
            target=target_ids_global[test_target_key],
            product=products_global[test_target_key][1],
            name=TARGET_NAMES[test_target_key],
        )
    content = SCHEME_TEMPLATE.format(build_entries="\n".join(entries), testables=testables)
    path = os.path.join(scheme_dir, f"{scheme_name}.xcscheme")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(content)
    print(f"wrote {os.path.relpath(path, ROOT)}")


if __name__ == "__main__":
    main()
