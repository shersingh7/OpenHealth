#!/usr/bin/env python3
"""Static signing-variant gate for OpenHealth full vs personal Team builds.

Asserts:
- Personal entitlements contain HealthKit=true and no iCloud/ubiquity keys
- Full entitlements retain the provisioned iCloud container
- PersonalDebug/PersonalRelease and Debug/Release exist at project and target
- Shared schemes reference those configurations
- No hardcoded Development Team
- Full and personal variants share bundle identity
"""
from __future__ import annotations

import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PBX = ROOT / "OpenHealth.xcodeproj" / "project.pbxproj"
FULL_ENTITLEMENTS = ROOT / "Resources" / "OpenHealth.entitlements"
PERSONAL_ENTITLEMENTS = ROOT / "Resources" / "OpenHealthPersonal.entitlements"
FULL_SCHEME = ROOT / "OpenHealth.xcodeproj" / "xcshareddata" / "xcschemes" / "OpenHealth.xcscheme"
PERSONAL_SCHEME = (
    ROOT / "OpenHealth.xcodeproj" / "xcshareddata" / "xcschemes" / "OpenHealthPersonal.xcscheme"
)

ICLOUD_KEYS = (
    "com.apple.developer.icloud-container-identifiers",
    "com.apple.developer.icloud-services",
    "com.apple.developer.ubiquity-container-identifiers",
    "com.apple.developer.ubiquity-kvstore-identifier",
    "com.apple.developer.icloud-container-environment",
)
REQUIRED_CONTAINER = "iCloud.com.shersingh7.openhealth"
REQUIRED_CONFIGS = ("Debug", "Release", "PersonalDebug", "PersonalRelease")


def load_entitlements(path: Path) -> dict:
    with path.open("rb") as fh:
        data = plistlib.load(fh)
    if not isinstance(data, dict):
        raise ValueError(f"{path} is not a dict plist")
    return data


def pbx_config_names(text: str, list_comment: str) -> list[str]:
    """Return XCConfigurationList buildConfiguration names for a list."""
    pattern = (
        rf"/\* {re.escape(list_comment)} \*/ = \{{.*?buildConfigurations = \((.*?)\);"
    )
    match = re.search(pattern, text, re.S)
    if not match:
        return []
    return re.findall(r"/\* ([^*]+) \*/", match.group(1))


def target_entitlements_by_config(text: str) -> dict[str, str]:
    """Map target configuration name -> CODE_SIGN_ENTITLEMENTS."""
    section = re.search(
        r"/\* Begin XCBuildConfiguration section \*/(.*?)/\* End XCBuildConfiguration section \*/",
        text,
        re.S,
    )
    if not section:
        return {}
    result: dict[str, str] = {}
    blocks = re.split(r"\n\t\t[A-Z0-9]+ /\*", section.group(1))
    # Also match the first block which still has the id prefix
    for raw in re.finditer(
        r"([A-Z0-9]+) /\* ([^*]+) \*/ = \{\s*isa = XCBuildConfiguration;\s*buildSettings = \{(.*?)\};\s*name = ([^;]+);",
        section.group(1),
        re.S,
    ):
        settings = raw.group(3)
        name = raw.group(4).strip().strip('"')
        if "CODE_SIGN_ENTITLEMENTS" not in settings:
            continue
        ent = re.search(r"CODE_SIGN_ENTITLEMENTS = ([^;]+);", settings)
        if ent:
            result[name] = ent.group(1).strip().strip('"')
    return result


def compilation_conditions_by_config(text: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for raw in re.finditer(
        r"isa = XCBuildConfiguration;\s*buildSettings = \{(.*?)\};\s*name = ([^;]+);",
        text,
        re.S,
    ):
        settings, name = raw.group(1), raw.group(2).strip().strip('"')
        match = re.search(r"SWIFT_ACTIVE_COMPILATION_CONDITIONS = ([^;]+);", settings)
        if match:
            result[name] = match.group(1)
    return result


def scheme_configurations(path: Path) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    found: dict[str, str] = {}
    for action in ("TestAction", "LaunchAction", "ProfileAction", "AnalyzeAction", "ArchiveAction"):
        match = re.search(rf"<{action}[^>]*buildConfiguration\s*=\s*\"([^\"]+)\"", text)
        if match:
            found[action] = match.group(1)
    return found


def bundle_ids_by_config(text: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for raw in re.finditer(
        r"isa = XCBuildConfiguration;\s*buildSettings = \{(.*?)\};\s*name = ([^;]+);",
        text,
        re.S,
    ):
        settings, name = raw.group(1), raw.group(2).strip().strip('"')
        match = re.search(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", settings)
        if match:
            result[name] = match.group(1).strip().strip('"')
    return result


def main() -> int:
    errors: list[str] = []

    if not PBX.exists():
        print("validate_signing_variants: FAILED")
        print(f"  - missing {PBX}")
        return 1

    text = PBX.read_text(encoding="utf-8")

    if not FULL_ENTITLEMENTS.exists():
        errors.append(f"missing {FULL_ENTITLEMENTS.relative_to(ROOT)}")
    if not PERSONAL_ENTITLEMENTS.exists():
        errors.append(f"missing {PERSONAL_ENTITLEMENTS.relative_to(ROOT)}")

    if FULL_ENTITLEMENTS.exists():
        try:
            full = load_entitlements(FULL_ENTITLEMENTS)
            if full.get("com.apple.developer.healthkit") is not True:
                errors.append("full entitlements must set com.apple.developer.healthkit = true")
            containers = full.get("com.apple.developer.icloud-container-identifiers") or []
            if REQUIRED_CONTAINER not in containers:
                errors.append(
                    f"full entitlements must retain iCloud container {REQUIRED_CONTAINER}"
                )
            services = full.get("com.apple.developer.icloud-services") or []
            if "CloudDocuments" not in services:
                errors.append("full entitlements must retain CloudDocuments iCloud service")
        except Exception as exc:  # noqa: BLE001 — surface parse failures as gate errors
            errors.append(f"failed to parse full entitlements: {exc}")

    if PERSONAL_ENTITLEMENTS.exists():
        try:
            personal = load_entitlements(PERSONAL_ENTITLEMENTS)
            if personal.get("com.apple.developer.healthkit") is not True:
                errors.append("personal entitlements must set com.apple.developer.healthkit = true")
            for key in ICLOUD_KEYS:
                if key in personal:
                    errors.append(f"personal entitlements must not contain {key}")
            # Any leftover ubiquity/icloud key not in the explicit list
            for key in personal:
                lowered = key.lower()
                if "icloud" in lowered or "ubiquity" in lowered:
                    if key not in ICLOUD_KEYS:
                        errors.append(f"personal entitlements must not contain {key}")
        except Exception as exc:  # noqa: BLE001
            errors.append(f"failed to parse personal entitlements: {exc}")

    project_configs = pbx_config_names(text, 'Build configuration list for PBXProject "OpenHealth"')
    target_configs = pbx_config_names(text, 'Build configuration list for PBXNativeTarget "OpenHealth"')
    for name in REQUIRED_CONFIGS:
        if name not in project_configs:
            errors.append(f"project configuration list missing {name}")
        if name not in target_configs:
            errors.append(f"target configuration list missing {name}")

    entitlements = target_entitlements_by_config(text)
    if entitlements.get("Debug") != "Resources/OpenHealth.entitlements":
        errors.append(
            f"Debug CODE_SIGN_ENTITLEMENTS must be Resources/OpenHealth.entitlements, got {entitlements.get('Debug')!r}"
        )
    if entitlements.get("Release") != "Resources/OpenHealth.entitlements":
        errors.append(
            f"Release CODE_SIGN_ENTITLEMENTS must be Resources/OpenHealth.entitlements, got {entitlements.get('Release')!r}"
        )
    if entitlements.get("PersonalDebug") != "Resources/OpenHealthPersonal.entitlements":
        errors.append(
            f"PersonalDebug CODE_SIGN_ENTITLEMENTS must be Resources/OpenHealthPersonal.entitlements, got {entitlements.get('PersonalDebug')!r}"
        )
    if entitlements.get("PersonalRelease") != "Resources/OpenHealthPersonal.entitlements":
        errors.append(
            f"PersonalRelease CODE_SIGN_ENTITLEMENTS must be Resources/OpenHealthPersonal.entitlements, got {entitlements.get('PersonalRelease')!r}"
        )

    conditions = compilation_conditions_by_config(text)
    for personal_name in ("PersonalDebug", "PersonalRelease"):
        value = conditions.get(personal_name, "")
        if "OPENHEALTH_PERSONAL" not in value:
            errors.append(f"{personal_name} must set SWIFT_ACTIVE_COMPILATION_CONDITIONS including OPENHEALTH_PERSONAL")
    for full_name in ("Debug", "Release"):
        value = conditions.get(full_name, "")
        if "OPENHEALTH_PERSONAL" in value:
            errors.append(f"{full_name} must not define OPENHEALTH_PERSONAL")

    if re.search(r"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]+;", text):
        errors.append("DEVELOPMENT_TEAM must not be hard-coded in shared project settings")

    bundles = bundle_ids_by_config(text)
    ids = {bundles[name] for name in REQUIRED_CONFIGS if name in bundles}
    if len(ids) > 1:
        errors.append(
            f"full and personal variants must share PRODUCT_BUNDLE_IDENTIFIER unless documented; found {sorted(ids)}"
        )

    if not FULL_SCHEME.exists():
        errors.append(f"missing {FULL_SCHEME.relative_to(ROOT)}")
    else:
        full_scheme = scheme_configurations(FULL_SCHEME)
        if full_scheme.get("LaunchAction") != "Debug":
            errors.append(f"OpenHealth scheme LaunchAction must use Debug, got {full_scheme.get('LaunchAction')!r}")
        if full_scheme.get("ArchiveAction") != "Release":
            errors.append(f"OpenHealth scheme ArchiveAction must use Release, got {full_scheme.get('ArchiveAction')!r}")

    if not PERSONAL_SCHEME.exists():
        errors.append(f"missing {PERSONAL_SCHEME.relative_to(ROOT)}")
    else:
        personal_scheme = scheme_configurations(PERSONAL_SCHEME)
        if personal_scheme.get("LaunchAction") != "PersonalDebug":
            errors.append(
                f"OpenHealthPersonal scheme LaunchAction must use PersonalDebug, got {personal_scheme.get('LaunchAction')!r}"
            )
        if personal_scheme.get("TestAction") != "PersonalDebug":
            errors.append(
                f"OpenHealthPersonal scheme TestAction must use PersonalDebug, got {personal_scheme.get('TestAction')!r}"
            )
        if personal_scheme.get("AnalyzeAction") != "PersonalDebug":
            errors.append(
                f"OpenHealthPersonal scheme AnalyzeAction must use PersonalDebug, got {personal_scheme.get('AnalyzeAction')!r}"
            )
        if personal_scheme.get("ProfileAction") != "PersonalRelease":
            errors.append(
                f"OpenHealthPersonal scheme ProfileAction must use PersonalRelease, got {personal_scheme.get('ProfileAction')!r}"
            )
        if personal_scheme.get("ArchiveAction") != "PersonalRelease":
            errors.append(
                f"OpenHealthPersonal scheme ArchiveAction must use PersonalRelease, got {personal_scheme.get('ArchiveAction')!r}"
            )

    if "OpenHealthPersonal.entitlements in Resources" in text:
        errors.append("OpenHealthPersonal.entitlements must not be in Copy Bundle Resources")
    if "OpenHealth.entitlements in Resources" in text:
        errors.append("OpenHealth.entitlements must not be in Copy Bundle Resources")

    if errors:
        print("validate_signing_variants: FAILED")
        for item in errors:
            print(f"  - {item}")
        return 1

    print("validate_signing_variants: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
