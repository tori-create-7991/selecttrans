#!/usr/bin/env python3
"""Relink a native SwiftPM product with code-signable app resource lookups.

SwiftPM regenerates its bundle accessors whenever it plans a build. Replay the
generated compiler/linker argument arrays after adjusting only those derived
files, then restore the files so ordinary `swift build` remains unaffected.
"""

import argparse
import json
from pathlib import Path
import re
import subprocess


def read_commands(manifest):
    commands = []
    current = None
    for line in manifest.read_text().splitlines():
        if re.fullmatch(r'  "[^\n]+":', line):
            current = {}
            commands.append(current)
        elif current is not None and line.startswith("    "):
            key, separator, value = line.strip().partition(": ")
            if separator and key in {"args", "inputs", "outputs"}:
                current[key] = json.loads(value)
            elif key == "tool":
                current[key] = value
    return commands


def prepare(build_directory, manifest, product):
    build_directory = build_directory.resolve(strict=True)
    executable = str(build_directory / product)
    commands = read_commands(manifest)
    links = [c for c in commands if c.get("outputs") == [executable]]
    if len(links) != 1 or links[0].get("tool") != "shell":
        raise RuntimeError(f"Cannot find the SwiftPM link command for {product}")
    link = links[0]
    linked_objects = set(link["inputs"])
    modules = []
    originals = {}
    old_lookup = "Bundle.main.bundleURL.appendingPathComponent("
    new_lookup = "(Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("

    for command in commands:
        if command.get("tool") != "shell" or not linked_objects.intersection(command.get("outputs", [])):
            continue
        for source in command.get("inputs", []):
            if not source.endswith("/DerivedSources/resource_bundle_accessor.swift"):
                continue
            accessor = Path(source).resolve(strict=True)
            if not accessor.is_relative_to(build_directory):
                raise RuntimeError(f"Resource accessor is outside the build directory: {accessor}")
            original = accessor.read_text()
            if original.count(old_lookup) != 1:
                raise RuntimeError(f"Unsupported SwiftPM resource accessor: {accessor}")
            originals[accessor] = original
            modules.append(command)

    if not modules:
        raise RuntimeError(f"No resource modules are linked into {product}")

    try:
        for accessor, original in originals.items():
            accessor.write_text(original.replace(old_lookup, new_lookup))
        for command in modules:
            arguments = [arg for arg in command["args"] if arg != "-parseable-output"]
            print(f"==> Recompiling app resource module: {arguments[arguments.index('-module-name') + 1]}", flush=True)
            subprocess.run(arguments, check=True)
        print(f"==> Relinking {product} with app resource accessors", flush=True)
        subprocess.run(link["args"], check=True)
    finally:
        for accessor, original in originals.items():
            accessor.write_text(original)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build_directory", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("product")
    arguments = parser.parse_args()
    prepare(arguments.build_directory, arguments.manifest, arguments.product)
