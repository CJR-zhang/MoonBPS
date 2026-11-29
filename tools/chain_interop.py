"""Verify image-free composition of three BPS1 updates against Floating IPS."""

import argparse
import json
from pathlib import Path
import random
import tempfile

from interop import CLI, ROOT, command, patch_bytes, run, sha, signed_offset, verify_file


def copy(opcode, length, delta):
    return command(opcode, length) + signed_offset(delta)


def fixture():
    source = random.Random(314159).randbytes(65536)
    first = source[:8192] + source[16384:24576] + b"xy" * 32768 + source[4096:8192]
    first_actions = b"".join([
        command(0, 8192),
        copy(2, 8192, 16384),
        command(1, 2) + b"xy",
        copy(3, 65534, 16384),
        copy(2, 4096, 4096 - 24576),
    ])

    start, finish, tail_start = 16387, 81913, 81885
    periodic = first[start:finish]
    second = periodic + b"moon" * 2048 + first[tail_start:]
    second_actions = b"".join([
        copy(2, len(periodic), start),
        command(1, 4) + b"moon",
        copy(3, 8188, len(periodic)),
        copy(2, len(first) - tail_start, tail_start - finish),
    ])

    start, finish = 65521, 69635
    tail_start = len(second) - 1024
    tag = b"fixture-v4"
    seed = second[start:finish] + second[tail_start:] + tag
    repeat = 120000
    extension = (seed * (repeat // len(seed) + 1))[:repeat]
    target = seed + extension
    final_actions = b"".join([
        copy(2, finish - start, start),
        copy(2, 1024, tail_start - finish),
        command(1, len(tag)) + tag,
        copy(3, repeat, 0),
    ])

    metadata = b"\x00release D\xff\x80\x00"
    inputs = {
        "a-b.bps": patch_bytes(source, first, b"release B", first_actions),
        "b-c.bps": patch_bytes(first, second, b"release C", second_actions),
        "c-d.bps": patch_bytes(second, target, metadata, final_actions),
    }
    wrong_second = bytes([second[0] ^ 1]) + second[1:]
    wrong_tail = patch_bytes(wrong_second, target, metadata, final_actions)
    return inputs, wrong_tail, source, target, metadata


def verify(flips, directory):
    inputs, wrong_tail, source, target, metadata = fixture()
    patches = directory / "patches"
    patches.mkdir()
    for name, data in inputs.items():
        (patches / name).write_bytes(data)
    assert {entry.name for entry in patches.iterdir()} == set(inputs)
    run(CLI + ["compose", *inputs, "result.bps"], patches)
    assert {entry.name for entry in patches.iterdir()} == {*inputs, "result.bps"}
    result = patches / "result.bps"

    # The incompatible last patch is itself a well-formed BPS1 input.
    (patches / "wrong-c-d.bps").write_bytes(wrong_tail)
    run(CLI + ["inspect", "wrong-c-d.bps"], patches)
    run(
        CLI + ["compose", "a-b.bps", "b-c.bps", "wrong-c-d.bps", "rejected.bps"],
        patches,
        "incompatible patches",
    )
    assert not (patches / "rejected.bps").exists()
    assert not list(patches.glob(".moonbps-*"))

    (directory / "source.bin").write_bytes(source)
    run([flips, "--apply", "--exact", result, "source.bin", "flips.bin"], directory)
    verify_file(directory / "flips.bin", target)
    run(CLI + ["apply", result, "source.bin", "moon.bin", "--block-size", "113"], directory)
    verify_file(directory / "moon.bin", target)
    run(CLI + ["metadata", result, "metadata.bin"], directory)
    verify_file(directory / "metadata.bin", metadata)
    return {
        "composeInputs": len(inputs),
        "combinedBytes": result.stat().st_size,
        "targetBytes": len(target),
        "targetSHA256": sha(target),
        "metadataSHA256": sha(metadata),
        "lateMismatchRejected": True,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flips", type=Path, required=True, help="official Flips v198 executable")
    args = parser.parse_args()
    flips = args.flips.resolve(strict=True)
    out = ROOT / "work" / "chain-interop"
    out.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=out))
    report = json.dumps(verify(flips, directory), indent=2)
    (directory / "report.json").write_text(report + "\n", encoding="utf-8", newline="\n")
    print(report)
    print("Evidence directory:", directory)


if __name__ == "__main__":
    main()
