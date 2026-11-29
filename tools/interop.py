"""Exercise the public MoonBPS CLI against the official Floating IPS binary."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import struct
import subprocess
import tempfile
import zlib


ROOT = Path(__file__).resolve().parents[1]
CLI = ["node", str(ROOT / "bin" / "moonbps.mjs")]


def run(command, cwd, expected_error=None):
    flags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    result = subprocess.run(
        list(map(str, command)),
        cwd=cwd,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=90,
        creationflags=flags,
    )
    if expected_error is None:
        if result.returncode != 0:
            raise RuntimeError(f"{command} returned {result.returncode}\n{result.stdout}{result.stderr}")
    elif result.returncode == 0 or expected_error not in result.stderr:
        raise AssertionError(f"expected {expected_error!r}\n{result.stdout}{result.stderr}")
    return result.stdout


def read_json(command, cwd):
    return json.loads(run(command, cwd))


def sha(data):
    return hashlib.sha256(data).hexdigest()


def wire_number(number):
    result = bytearray()
    while number >= 128:
        result.append(number & 127)
        number = (number >> 7) - 1
    result.append(number | 128)
    return bytes(result)


def signed_offset(delta):
    return wire_number(2 * abs(delta) + (delta < 0))


def command(op, size):
    return wire_number(((size - 1) << 2) | op)


def patch_bytes(old, new, metadata, actions):
    fields = b"".join(map(wire_number, (len(old), len(new), len(metadata))))
    before_crc = b"BPS1" + fields + metadata + actions + struct.pack(
        "<II", zlib.crc32(old), zlib.crc32(new)
    )
    return before_crc + struct.pack("<I", zlib.crc32(before_crc))


def corpus():
    rng = random.Random(0x42505331)
    tiles = rng.randbytes(131072)
    new_tiles = tiles[:32768] + tiles[65536:98304] + b"tile-v2" * 2048 + tiles[32768:65536]
    yield "map-tiles", tiles, new_tiles
    model = rng.randbytes(98304)
    new_model = b"model-v2" + model[8192:70000] + b"\x00" * 16384 + model[:8192]
    yield "model-pack", model, new_model
    ui = rng.randbytes(32768)
    new_ui = ui[:16384] + rng.randbytes(32768)
    yield "ui-archive", ui, new_ui
    disjoint = rng.randbytes(16384)
    yield "full-replacement", disjoint, rng.randbytes(100013)


def verify_file(path, expected):
    if path.read_bytes() != expected:
        raise AssertionError(f"decoded bytes differ in {path}")


def cross_apply(flips, directory, old, new):
    (directory / "source.bin").write_bytes(old)
    (directory / "target.bin").write_bytes(new)
    metadata = b"\x00fixture:\xff\x00"
    (directory / "metadata.bin").write_bytes(metadata)

    run([flips, "--create", "--exact", "--bps", "source.bin", "target.bin", "flips.bps"], directory)
    report_flips = read_json(CLI + ["inspect", "flips.bps"], directory)
    run(CLI + ["apply", "flips.bps", "source.bin", "via-moon.bin", "--block-size", "257"], directory)
    verify_file(directory / "via-moon.bin", new)

    run(CLI + ["create", "source.bin", "target.bin", "moon.bps", "--metadata", "metadata.bin"], directory)
    report_moon = read_json(CLI + ["inspect", "moon.bps"], directory)
    assert report_moon["metadataBytes"] == len(metadata)
    run([flips, "--apply", "--exact", "moon.bps", "source.bin", "via-flips.bin"], directory)
    verify_file(directory / "via-flips.bin", new)
    run(CLI + ["create-linear", "source.bin", "target.bin", "linear.bps"], directory)
    run([flips, "--apply", "--exact", "linear.bps", "source.bin", "via-flips-linear.bin"], directory)
    verify_file(directory / "via-flips-linear.bin", new)

    return {
        "sourceBytes": len(old),
        "targetBytes": len(new),
        "targetSHA256": sha(new),
        "flipsPatchBytes": (directory / "flips.bps").stat().st_size,
        "moonPatchBytes": (directory / "moon.bps").stat().st_size,
        "linearPatchBytes": (directory / "linear.bps").stat().st_size,
        "flipsActions": report_flips["actions"],
        "moonActions": report_moon["actions"],
    }


def explicit_overlap(flips, directory):
    old = b"ABCDEFGH"
    # The 1 MiB copy begins just after a single X and overlaps its own writes.
    # The last copy moves the independent target cursor backwards.
    repeat = 1024 * 1024
    new = b"ABXGHDE" + b"X" + b"X" * repeat + b"ABXG"
    actions = b"".join([
        command(0, 2),
        command(1, 1), b"X",
        command(2, 2), signed_offset(6),
        command(2, 2), signed_offset(-5),
        command(1, 1), b"X",
        command(3, repeat), signed_offset(7),
        command(3, 4), signed_offset(-(repeat + 7)),
    ])
    metadata = b"\x00\xff\xfe\x80"
    patch = patch_bytes(old, new, metadata, actions)
    (directory / "old.bin").write_bytes(old)
    (directory / "explicit.bps").write_bytes(patch)
    report = read_json(CLI + ["inspect", "explicit.bps"], directory)
    assert report["metadataBytes"] == len(metadata)
    assert report["actions"] == {"sourceRead": 1, "targetRead": 2, "sourceCopy": 2, "targetCopy": 2}
    for block in [257, 65536]:
        run(CLI + ["apply", "explicit.bps", "old.bin", f"via-moon-{block}.bin", "--block-size", block], directory)
        verify_file(directory / f"via-moon-{block}.bin", new)
    run([flips, "--apply", "--exact", "explicit.bps", "old.bin", "via-flips.bin"], directory)
    verify_file(directory / "via-flips.bin", new)
    return {"targetBytes": len(new), "patchBytes": len(patch), "targetSHA256": sha(new)}


def multiversion(flips, directory):
    source = random.Random(31).randbytes(65536)
    intermediate = source[:16384] + source[32768:65536] + b"p3xn" * 4096
    target = intermediate[14000:55000] + b"roll" * 16384 + intermediate[:14000]
    for name, data in [("a.bin", source), ("b.bin", intermediate), ("c.bin", target)]:
        (directory / name).write_bytes(data)
    run([flips, "--create", "--exact", "--bps", "a.bin", "b.bin", "ab.bps"], directory)
    run([flips, "--create", "--exact", "--bps", "b.bin", "c.bin", "bc.bps"], directory)
    direct = patch_bytes(source, target, b"full", command(1, len(target)) + target)
    (directory / "direct.bps").write_bytes(direct)
    plan = read_json(CLI + ["route", "a.bin", str(len(target)), f"{zlib.crc32(target):08x}",
                           "direct.bps", "bc.bps", "ab.bps"], directory)
    assert [Path(step["id"]).name for step in plan["steps"]] == ["ab.bps", "bc.bps"]
    expected_cost = sum((directory / name).stat().st_size for name in ("ab.bps", "bc.bps"))
    assert int(plan["totalBytes"]) == expected_cost < len(direct)
    compose_only = directory / "patches-only"
    compose_only.mkdir()
    for name in ("ab.bps", "bc.bps"):
        (directory / name).replace(compose_only / name)
    run(CLI + ["compose", "ab.bps", "bc.bps", "combined.bps"], compose_only)
    assert sorted(file.name for file in compose_only.iterdir()) == ["ab.bps", "bc.bps", "combined.bps"]
    combined = compose_only / "combined.bps"
    run([flips, "--apply", "--exact", combined, "a.bin", "via-flips.bin"], directory)
    verify_file(directory / "via-flips.bin", target)
    run(CLI + ["apply", combined, "a.bin", "via-moon.bin", "--block-size", "222"], directory)
    verify_file(directory / "via-moon.bin", target)
    for start, length in [(0, 144), (40701, 551), (len(target)-122, 122), (len(target), 0)]:
        out = f"window-{start}.bin"
        run(CLI + ["preview", combined, "a.bin", str(start), str(length), out], directory)
        verify_file(directory / out, target[start:start + length])
    run(CLI + ["compose", "bc.bps", "ab.bps", "wrong.bps"], compose_only, "incompatible patches")
    assert not (compose_only / "wrong.bps").exists()
    run(CLI + ["route", "a.bin", str(len(target)), "cafebabe", compose_only / "ab.bps", compose_only / "bc.bps"], directory,
        "no BPS1 update route")
    return {"routeBytes": expected_cost, "directLiteralBytes": len(direct), "combinedBytes":
            combined.stat().st_size, "composeInputs": 2, "targetBytes": len(target),
            "targetSHA256": sha(target), "previewWindows": 4}


def literal_file(directory):
    size = 8 * 1024 * 1024 + 7
    old = b"local asset header"
    expected = random.Random(0x8B105).randbytes(size)
    patch = patch_bytes(old, expected, b"literal transfer", command(1, size) + expected)
    (directory / "source.bin").write_bytes(old)
    (directory / "literal.bps").write_bytes(patch)
    info = read_json(CLI + ["inspect", "literal.bps"], directory)
    assert info["patchBytes"] == len(patch) and info["actions"]["targetRead"] == 1
    run(CLI + ["apply", "literal.bps", "source.bin", "decoded.bin", "--block-size", "4093"], directory)
    verify_file(directory / "decoded.bin", expected)
    return {"patchBytes": len(patch), "targetBytes": size, "targetSHA256": sha(expected), "blockBytes": 4093}


def reject_and_preserve(directory):
    old = b"a"
    new = b"b"
    valid = patch_bytes(old, new, b"", command(1, 1) + b"b")
    (directory / "source.bin").write_bytes(old)
    (directory / "wrong-source.bin").write_bytes(b"x")
    (directory / "destination.bin").write_bytes(b"keep this file")
    invalid = {
        "patch-crc": (valid[:-1] + bytes([valid[-1] ^ 1]), "patch CRC-32 mismatch"),
        "target-crc": (patch_bytes(old, b"c", b"", command(1, 1) + b"b"), "target CRC-32 mismatch"),
        "target-history": (patch_bytes(old, new, b"", command(3, 1) + b"\x80"), "already written"),
        "truncated-literal": (patch_bytes(old, new, b"", command(1, 1)), "truncated target literal"),
        "truncated-file": (valid[:16], "shorter than a BPS1"),
    }
    for name, (data, message) in invalid.items():
        (directory / (name + ".bps")).write_bytes(data)
        run(CLI + ["apply", name + ".bps", "source.bin", "missing.bin"], directory, message)
        assert not (directory / "missing.bin").exists()
    (directory / "valid.bps").write_bytes(valid)
    run(CLI + ["apply", "valid.bps", "wrong-source.bin", "missing.bin"], directory, "source CRC-32 mismatch")
    assert not (directory / "missing.bin").exists()
    run(CLI + ["apply", "valid.bps", "source.bin", "destination.bin"], directory, "EEXIST")
    verify_file(directory / "destination.bin", b"keep this file")
    run(CLI + ["apply", "valid.bps", "source.bin", "source.bin"], directory, "EEXIST")
    verify_file(directory / "source.bin", old)
    assert not list(directory.glob(".moonbps-*"))
    return [*invalid, "wrong-source", "preexisting-destination", "in-place-destination"]


def staging_cleanup_failure(directory):
    (directory / "source.bin").write_bytes(b"old")
    patch = patch_bytes(b"old", b"new", b"", command(1, 3) + b"new")
    (directory / "good.bps").write_bytes(patch)
    (directory / "bad.bps").write_bytes(patch[:-1] + bytes([patch[-1] ^ 1]))
    shim = directory / "cleanup-failure.mjs"
    shim.write_text(
        'import fs from "node:fs";\n'
        'import path from "node:path";\n'
        'import { syncBuiltinESMExports } from "node:module";\n'
        'const rmdir = fs.rmdirSync;\n'
        'fs.rmdirSync = (filename, ...args) => {\n'
        '  if (path.basename(filename).startsWith(".moonbps-")) {\n'
        '    throw Object.assign(new Error("injected cleanup failure"), { code: "EBUSY" });\n'
        '  }\n'
        '  return rmdir(filename, ...args);\n'
        '};\n'
        'syncBuiltinESMExports();\n',
        encoding="utf-8",
    )
    command_line = [CLI[0], "--import", shim.as_uri(), *CLI[1:]]
    run(command_line + ["apply", "good.bps", "source.bin", "published.bin"], directory)
    verify_file(directory / "published.bin", b"new")
    run(command_line + ["apply", "bad.bps", "source.bin", "missing.bin"], directory, "patch CRC-32 mismatch")
    assert not (directory / "missing.bin").exists()
    leftovers = sorted(directory.glob(".moonbps-*"))
    assert len(leftovers) == 2
    for staged_directory in leftovers:
        staged_directory.rmdir()
    return {"publishedOutputPreserved": True, "originalFailurePreserved": True}


def simultaneous_publish(directory):
    source = b"same installed version"
    outputs = [b"variant A" * 10000, b"variant B" * 6000]
    (directory / "source.bin").write_bytes(source)
    children = []
    flags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    for n, target in enumerate(outputs):
        filename = f"variant-{n}.bps"
        (directory / filename).write_bytes(patch_bytes(source, target, b"", command(1, len(target)) + target))
        children.append(subprocess.Popen(
            CLI + ["apply", filename, "source.bin", "single.bin", "--block-size", "251"],
            cwd=directory, stdout=subprocess.PIPE, stderr=subprocess.PIPE, creationflags=flags,
        ))
    winners = []
    for n, child in enumerate(children):
        _, stderr = child.communicate(timeout=90)
        if child.returncode == 0:
            winners.append(n)
        else:
            assert b"EEXIST" in stderr, stderr
    assert len(winners) == 1
    verify_file(directory / "single.bin", outputs[winners[0]])
    assert not list(directory.glob(".moonbps-*"))
    return {"successes": 1, "refusedDuplicates": 1}


def empty_images(directory):
    for index, (old, new) in enumerate([(b"", b""), (b"abc", b""), (b"", b"abc")]):
        case = directory / str(index)
        case.mkdir()
        (case / "source.bin").write_bytes(old)
        (case / "target.bin").write_bytes(new)
        run(CLI + ["create", "source.bin", "target.bin", "empty.bps"], case)
        run(CLI + ["apply", "empty.bps", "source.bin", "actual.bin"], case)
        verify_file(case / "actual.bin", new)
    return 3


def metadata_files(directory):
    old = b"before metadata check"
    new = b"after metadata check"
    metadata = (b"\x00\xff\x80BPS-metadata\x00" * 4900) + b"end"
    (directory / "old.bin").write_bytes(old)
    (directory / "new.bin").write_bytes(new)
    (directory / "metadata.bin").write_bytes(metadata)
    # Independent patch construction crosses the default 64 KiB metadata read window.
    patch = patch_bytes(old, new, metadata, command(1, len(new)) + new)
    (directory / "independent.bps").write_bytes(patch)
    run(CLI + ["metadata", "independent.bps", "extracted.bin"], directory)
    verify_file(directory / "extracted.bin", metadata)
    run(CLI + ["create", "old.bin", "new.bin", "roundtrip.bps", "--metadata", "extracted.bin"], directory)
    run(CLI + ["metadata", "roundtrip.bps", "roundtrip.bin"], directory)
    verify_file(directory / "roundtrip.bin", metadata)
    run(CLI + ["metadata", "independent.bps", "extracted.bin"], directory, "EEXIST")
    verify_file(directory / "extracted.bin", metadata)

    empty = patch_bytes(old, new, b"", command(1, len(new)) + new)
    (directory / "empty.bps").write_bytes(empty)
    run(CLI + ["metadata", "empty.bps", "empty.bin"], directory)
    verify_file(directory / "empty.bin", b"")
    corrupt = bytearray(patch)
    corrupt[64] ^= 1
    (directory / "corrupt.bps").write_bytes(corrupt)
    run(CLI + ["metadata", "corrupt.bps", "missing.bin"], directory, "patch CRC-32 mismatch")
    assert not (directory / "missing.bin").exists()
    assert not list(directory.glob(".moonbps-*"))
    return {"bytes": len(metadata), "sha256": sha(metadata), "crcFailurePreservesDestination": True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flips", type=Path, required=True, help="official Flips v198 executable")
    args = parser.parse_args()
    flips = args.flips.resolve(strict=True)
    out_root = ROOT / "work" / "interop"
    out_root.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="run-", dir=out_root))
    report = {"flipsExecutableSHA256": sha(flips.read_bytes()), "bidirectional": {}}
    for name, old, new in corpus():
        case = work / name
        case.mkdir()
        report["bidirectional"][name] = cross_apply(flips, case, old, new)
    for name, test in [
        ("explicitOverlap", lambda case: explicit_overlap(flips, case)),
        ("multiVersion", lambda case: multiversion(flips, case)),
        ("literalFile", literal_file),
        ("rejected", reject_and_preserve),
        ("emptyImages", empty_images),
        ("simultaneousPublication", simultaneous_publish),
        ("stagingCleanupFailure", staging_cleanup_failure),
        ("binaryMetadata", metadata_files),
    ]:
        case = work / name
        case.mkdir()
        report[name] = test(case)
    proof = json.dumps(report, indent=2)
    (work / "report.json").write_text(proof + "\n", encoding="utf-8", newline="\n")
    print(proof)
    print("Saved evidence to", work)


if __name__ == "__main__":
    main()
