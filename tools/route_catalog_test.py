"""Regression checks for the route CLI and its on-disk patch catalogs."""

import json
from pathlib import Path
import subprocess
import tempfile
import zlib

from interop import CLI, ROOT, command, patch_bytes, read_json, run


NO_PATCH_READS = """import fs from "node:fs";
import { syncBuiltinESMExports } from "node:module";
const open = fs.openSync;
const read = fs.readSync;
const close = fs.closeSync;
const patches = new Set();

fs.openSync = (filename, ...args) => {
  const fd = open(filename, ...args);
  if (typeof filename === "string" && filename.endsWith(".bps")) {
    patches.add(fd);
  }
  return fd;
};
fs.readSync = (fd, ...args) => {
  if (patches.has(fd)) {
    throw new Error("read a patch before route preflight finished");
  }
  return read(fd, ...args);
};
fs.closeSync = fd => {
  const result = close(fd);
  patches.delete(fd);
  return result;
};
syncBuiltinESMExports();
"""


def write_catalog(filename, paths):
    filename.write_text(json.dumps(paths, ensure_ascii=False), encoding="utf-8")


def route_arguments(source, target):
    return ["route", source, str(len(target)), f"{zlib.crc32(target):08x}"]


def assert_route(result, paths):
    assert [Path(step["id"]) for step in result["steps"]] == paths, result
    assert int(result["totalBytes"]) == sum(path.stat().st_size for path in paths), result


def compatibility_cases(directory, first, second, direct, catalog, source, target):
    route = route_arguments("source.bin", target)
    positional = read_json(CLI + route + [first, second, direct], directory)
    assert_route(positional, [first, second])

    budget = first.stat().st_size + second.stat().st_size + direct.stat().st_size
    mixed = read_json(
        CLI + route + ["--catalog", catalog, "--scan-budget", str(budget), direct],
        directory,
    )
    assert mixed == positional, mixed
    assert read_json(
        CLI + route_arguments("source.bin", source) + ["--scan-budget", "0"], directory
    ) == {"totalBytes": "0", "steps": []}

    # An unrelated corrupted edge still fails the full validation even for a zero-hop route.
    broken = directory / "invalid-crc.bps"
    data = direct.read_bytes()
    broken.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
    run(
        CLI + route_arguments("source.bin", source) + [broken],
        directory,
        "patch CRC-32 mismatch",
    )


def preflight_cases(directory, first, second, catalog, target):
    preload = directory / "no-patch-reads.mjs"
    preload.write_text(NO_PATCH_READS, encoding="utf-8")
    guarded_cli = [CLI[0], "--import", preload.as_uri(), *CLI[1:]]
    route = route_arguments("source.bin", target)
    run(
        guarded_cli + route + ["--catalog", catalog, first],
        directory,
        "duplicate patch path",
    )
    sum_bytes = first.stat().st_size + second.stat().st_size
    run(
        guarded_cli + route + ["--catalog", catalog, "--scan-budget", str(sum_bytes - 1)],
        directory,
        "catalog scan budget exceeded",
    )
    run(
        guarded_cli + route_arguments("missing.bin", target) + ["--catalog", catalog],
        directory,
        "ENOENT",
    )
    overflow = ["route", "missing.bin", "18446744073709551616", "00000000"]
    run(guarded_cli + overflow + [first], directory, "target byte length exceeds UInt64")

    malformed = directory / "malformed.json"
    for content in (b"{", b"{}", b'[""]', b"[null]", b'["bad-\xff.bps"]'):
        malformed.write_bytes(content)
        run(
            guarded_cli + route + ["--catalog", malformed],
            directory,
            "invalid patch catalog",
        )


def large_catalog_case(directory, source, target, edge):
    data = edge.read_bytes()
    choices = []
    for index in range(320):
        name = f"update candidate {index:04d}-" + "long-label-" * 9 + "edge.bps"
        choices.append(name)
        (directory / name).write_bytes(data)
    catalog = directory / "many.json"
    # Reverse input order so the result checks deterministic ordering by patch ID.
    write_catalog(catalog, choices[::-1])
    route = route_arguments(source, target)
    positional_chars = len(subprocess.list2cmdline(CLI + route + choices))
    assert positional_chars > 32_767
    total_bytes = len(data) * len(choices)
    selected = read_json(
        CLI + route + ["--catalog", catalog, "--scan-budget", str(total_bytes)],
        directory,
    )
    assert_route(selected, [directory / choices[0]])
    return {"candidates": len(choices), "positionalCommandChars": positional_chars}


def main():
    scratch = ROOT / "work" / "route-catalog"
    if scratch.resolve() != scratch:
        raise RuntimeError("test work directory must stay at work/route-catalog")
    scratch.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=scratch))

    source = b"A" * 4096
    intermediate = source[:-1] + b"B"
    target = source[:-2] + b"CX"
    (directory / "source.bin").write_bytes(source)

    # Catalog paths resolve from the JSON file, which sits in a subdirectory.
    releases = directory / "release \u03b2"
    releases.mkdir()
    first = releases / "a to b \u65b0.bps"
    second = releases / "b to c.bps"
    direct = directory / "direct.bps"
    first.write_bytes(
        patch_bytes(source, intermediate, b"", command(0, 4095) + command(1, 1) + b"B")
    )
    second.write_bytes(
        patch_bytes(intermediate, target, b"", command(0, 4094) + command(1, 2) + b"CX")
    )
    direct.write_bytes(patch_bytes(source, target, b"", command(1, len(target)) + target))
    catalog = releases / "patches.json"
    write_catalog(catalog, [first.name, second.name])

    compatibility_cases(directory, first, second, direct, catalog, source, target)
    preflight_cases(directory, first, second, catalog, target)
    evidence = large_catalog_case(directory, "source.bin", intermediate, first)
    print(json.dumps({"routeCatalog": "passed", **evidence}, indent=2))
    print(f"Test artifacts: {directory}")


if __name__ == "__main__":
    main()
