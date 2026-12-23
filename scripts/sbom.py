#!/usr/bin/env python3
"""Write a deterministic CycloneDX inventory of the built universal executable."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

BINARY = Path(".build/dist/usbtrail")
REPO = "https://github.com/sbabicz-labs/usbtrail"


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def properties(**fields):
    return [{"name": "usbtrail:" + key, "value": value} for key, value in fields.items()]


def libraries(arch):
    result = []
    for row in run("xcrun", "otool", "-arch", arch, "-L", BINARY).splitlines()[1:]:
        match = re.fullmatch(
            r"\s*(\S+) \(compatibility version ([\d.]+), current version ([\d.]+)(, weak)?\)", row
        )
        if not match or not match[1].startswith(("/usr/lib/", "/System/Library/Frameworks/")):
            sys.exit("Unrecognized load command. Review the binary before publishing its SBOM.")
        path, compatibility, current, weak = match.groups()
        result.append({
            "bom-ref": "macos:" + path,
            "type": "framework" if ".framework/" in path else "library",
            "name": Path(path).name,
            "supplier": {"name": "Apple Inc."},
            "scope": "optional" if weak else "required",
            # SDK link fields are not the installed OS's library versions.
            "properties": properties(install_name=path, linker_current=current, linker_compatibility=compatibility),
        })
    return sorted(result, key=lambda dep: dep["bom-ref"])


def inventory(tag):
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag):
        sys.exit("Use a stable vMAJOR.MINOR.PATCH tag")
    revision = run("git", "rev-parse", "HEAD")
    if run("git", "status", "--porcelain", "--", "Package.swift", "Sources", "scripts/build-macos.sh"):
        sys.exit("Commit the build inputs before generating a release inventory")
    if json.loads(run("xcrun", "swift", "package", "dump-package"))["dependencies"]:
        sys.exit("External packages detected. Extend the inventory to include SwiftPM dependencies.")
    if sorted(run("xcrun", "lipo", "-archs", BINARY).split()) != ["arm64", "x86_64"]:
        sys.exit("Expected a universal arm64 and x86_64 build")
    components = libraries("arm64")
    refs = [dep["bom-ref"] for dep in components]
    if not refs or len(refs) != len(set(refs)) or components != libraries("x86_64"):
        sys.exit("Missing, duplicate or architecture-specific dependencies require review")
    digest = hashlib.sha256(BINARY.read_bytes()).hexdigest()
    application = {
        "bom-ref": "urn:sha256:" + digest,
        "type": "application",
        "name": "usbtrail",
        "version": tag[1:],
        "supplier": {"name": "sbabicz-labs"},
        "hashes": [{"alg": "SHA-256", "content": digest}],
        "externalReferences": [
            {"type": "vcs", "url": REPO + "/commit/" + revision},
            {"type": "distribution", "url": REPO + "/releases/download/" + tag + "/usbtrail"},
        ],
        "properties": properties(commit=revision, architectures="arm64,x86_64", swiftpm_dependencies="0"),
    }
    return {
        "$schema": "http://cyclonedx.org/schema/bom-1.6.schema.json",
        "bomFormat": "CycloneDX",
        "specVersion": "1.6",
        "version": 1,
        "metadata": {
            "component": application,
            "properties": properties(scope="Executable and direct macOS load commands. OS transitive graph omitted."),
        },
        "components": components,
        "dependencies": [{"ref": application["bom-ref"], "dependsOn": refs}],
        "compositions": [{"aggregate": "incomplete", "assemblies": [application["bom-ref"]]}],
    }


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/sbom.py vMAJOR.MINOR.PATCH")
    print(json.dumps(inventory(sys.argv[1]), indent=2, sort_keys=True))
