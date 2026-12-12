#!/usr/bin/env python3
"""Emit the vcpkg manifest or SHA-256 for the selected root features."""

import argparse
import hashlib
import json
import sys
from pathlib import Path


def feature_names(entries):
    return {entry if isinstance(entry, str) else entry["name"] for entry in entries}


def root_feature_dependencies(package, dependencies):
    names = set()
    for dependency in dependencies:
        if isinstance(dependency, dict) and dependency["name"] == package:
            names.update(feature_names(dependency.get("features", [])))
    return names


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hash", action="store_true", help="emit the SHA-256 instead of JSON")
    parser.add_argument("manifest", type=Path)
    parser.add_argument("features", nargs="+")
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    package = manifest.get("name")
    # Keep named feature references and let vcpkg evaluate platform expressions.
    pending = set(args.features) | feature_names(manifest.get("default-features", []))
    pending.update(root_feature_dependencies(package, manifest.get("dependencies", [])))
    features = manifest["features"]
    selected = {}
    while pending:
        name = pending.pop()
        if name not in features:
            parser.error(f"feature {name!r} missing from {args.manifest}")
        selected[name] = features[name]
        dependencies = selected[name].get("dependencies", [])
        pending.update(root_feature_dependencies(package, dependencies) - selected.keys())
    manifest["features"] = selected

    data = (json.dumps(manifest, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")
    if args.hash:
        print(hashlib.sha256(data).hexdigest())
    else:
        sys.stdout.buffer.write(data)


if __name__ == "__main__":
    main()
