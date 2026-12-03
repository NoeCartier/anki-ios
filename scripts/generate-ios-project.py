#!/usr/bin/env python3
"""Generate the iOS project and carry forward local signing settings."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile


APP = Path(__file__).resolve().parent.parent / "App"
PROJECT = APP / "AnkiIOS.xcodeproj" / "project.pbxproj"
CREDENTIAL_SOURCES = {
    "SyncCredentialStore.swift": ["AnkiIOS", "AnkiMac"],
    "SyncCredentialStoreTests.swift": ["AnkiIOSTests"],
}
LOCAL_SETTINGS = {
    "AD_HOC_CODE_SIGNING_ALLOWED",
    "CURRENT_PROJECT_VERSION",
    "DEVELOPMENT_TEAM",
    "MARKETING_VERSION",
    "OTHER_CODE_SIGN_FLAGS",
    "PRODUCT_BUNDLE_IDENTIFIER",
}


def read_project():
    return plistlib.loads(
        subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", str(PROJECT)])
    )


def settings_for(objects, owner):
    configs = objects[owner["buildConfigurationList"]]["buildConfigurations"]
    settings = {}
    for key in configs:
        config = objects[key]
        if "baseConfigurationReference" in config or "baseConfigurationReferenceAnchor" in config:
            raise RuntimeError("Local xcconfig references must be defined in the XcodeGen spec before regeneration.")
        settings[config["name"]] = {
            name: value
            for name, value in config["buildSettings"].items()
            if name.split("[", 1)[0] in LOCAL_SETTINGS
            or name.startswith(("CODE_SIGN", "PROVISIONING_PROFILE"))
        }
    return settings


def local_settings(project):
    objects = project["objects"]
    root = objects[project["rootObject"]]
    target_attributes = root.get("attributes", {}).get("TargetAttributes", {})
    targets = {}
    for key in root["targets"]:
        target = objects[key]
        attributes = {
            name: value for name, value in target_attributes.get(key, {}).items()
            if name in ("DevelopmentTeam", "ProvisioningStyle")
        }
        targets[target["name"]] = {
            "settings": {"configs": settings_for(objects, target)},
            "attributes": attributes,
        }
    return {"settings": {"configs": settings_for(objects, root)}, "targets": targets}


def verify_sources(project):
    objects = project["objects"]
    root = objects[project["rootObject"]]
    owners = {name: [] for name in CREDENTIAL_SOURCES}
    for target_id in root["targets"]:
        target = objects[target_id]
        for key in target["buildPhases"]:
            phase = objects[key]
            if phase["isa"] != "PBXSourcesBuildPhase":
                continue
            for build_file in phase["files"]:
                file_ref = objects[build_file].get("fileRef")
                path = objects.get(file_ref, {}).get("path", "")
                name = Path(path).name
                if name in owners:
                    owners[name].append(target["name"])
    for name, targets in CREDENTIAL_SOURCES.items():
        if sorted(owners[name]) != sorted(targets):
            raise RuntimeError(f"{name} must compile exactly once in {', '.join(targets)}.")


def contains(actual, expected):
    if isinstance(expected, dict):
        return isinstance(actual, dict) and all(
            key in actual and contains(actual[key], value) for key, value in expected.items()
        )
    return actual == expected


def main():
    original = PROJECT.read_bytes() if PROJECT.exists() else None
    preserved = local_settings(read_project()) if original is not None else {}
    spec = {"include": ["project.yml"], **preserved}

    with tempfile.NamedTemporaryFile(mode="w", suffix=".json", prefix=".xcodegen-", dir=APP) as overlay:
        json.dump(spec, overlay)
        overlay.flush()
        try:
            subprocess.run(["xcodegen", "generate", "--spec", overlay.name], cwd=APP, check=True)
            generated = read_project()
            verify_sources(generated)
            if preserved and not contains(local_settings(generated), preserved):
                raise RuntimeError("XcodeGen did not preserve the existing signing or version values.")
        except BaseException:
            if original is not None:
                with tempfile.NamedTemporaryFile(dir=PROJECT.parent, delete=False) as backup:
                    backup.write(original)
                Path(backup.name).replace(PROJECT)
            raise

    print("Verified credential source targets and preserved existing local signing settings.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
