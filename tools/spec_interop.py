"""Cross-check independently framed BPS1 boundary cases with Floating IPS."""

import argparse
import json
from pathlib import Path
import random
import struct
import tempfile
import zlib

from interop import CLI, ROOT, command, patch_bytes, read_json, run, sha, signed_offset, verify_file, wire_number


def header(source_size, target_size, metadata):
    return b"BPS1" + b"".join(map(wire_number, (source_size, target_size, len(metadata)))) + metadata


def boundary_inputs():
    source = random.Random(0x425053).randbytes(16512)
    metadata = (bytes(range(256)) * 65)[:16512]
    literal = bytes(range(33))
    prefix = source[8256:8288] + literal + source[65:98]
    written = prefix + prefix[-3:] * 1376 + source[7:40]
    target = written + written[2:4131] + source[104:136] + source[73:74]

    # The output oracle above uses byte slices and repetition. The wire uses
    # separate signed cursors, which advance only on their matching Copy opcode.
    actions = b"".join([
        command(2, 32), signed_offset(8256),
        command(1, 33), literal,
        command(0, 33),
        command(3, 4128), signed_offset(95),
        command(2, 33), signed_offset(7 - 8288),
        command(3, 4129), signed_offset(2 - 4223),
        command(2, 32), signed_offset(64),
        command(2, 1), signed_offset(-63),
    ])
    assert wire_number(127) == b"\xff"
    assert wire_number(128) == b"\x00\x80"
    assert wire_number(16511) == b"\x7f\xff"
    assert wire_number(16512) == b"\x00\x00\x80"
    assert command(3, 4128) == b"\x7f\xff"
    assert command(3, 4129) == b"\x03\x00\x80"
    return source, target, metadata, actions


def supported_vector(flips, directory):
    source, target, metadata, actions = boundary_inputs()
    expected_header = header(len(source), len(target), metadata)
    patch = patch_bytes(source, target, metadata, actions)
    (directory / "source.bin").write_bytes(source)
    (directory / "target.bin").write_bytes(target)
    (directory / "boundary.bps").write_bytes(patch)
    counts = {"sourceRead": 1, "targetRead": 1, "sourceCopy": 4, "targetCopy": 2}
    details = read_json(CLI + ["inspect", "boundary.bps"], directory)
    assert int(details["sourceBytes"]) == len(source)
    assert int(details["targetBytes"]) == len(target)
    assert details["metadataBytes"] == len(metadata)
    assert details["actions"] == counts

    blocks = [1, 127, 128, 4093]
    for block in blocks:
        output = f"moon-{block}.bin"
        run(CLI + ["apply", "boundary.bps", "source.bin", output, "--block-size", block], directory)
        verify_file(directory / output, target)
    run([flips, "--apply", "--exact", "boundary.bps", "source.bin", "flips.bin"], directory)
    verify_file(directory / "flips.bin", target)

    # Composition accepts only two patches. A deliberately different metadata
    # field on the first patch detects selecting the wrong stage's metadata.
    only_patches = directory / "patches-only"
    only_patches.mkdir()
    (only_patches / "identity.bps").write_bytes(
        patch_bytes(source, source, b"discard-this-metadata", command(0, len(source)))
    )
    (only_patches / "boundary.bps").write_bytes(patch)
    run(CLI + ["compose", "identity.bps", "boundary.bps", "combined.bps"], only_patches)
    combined = only_patches / "combined.bps"
    assert combined.read_bytes().startswith(expected_header), "downstream binary metadata changed"
    run([flips, "--apply", "--exact", combined, "source.bin", "flips-composed.bin"], directory)
    verify_file(directory / "flips-composed.bin", target)

    (directory / "metadata.bin").write_bytes(metadata)
    for mode in ("create", "create-linear"):
        output = f"{mode}.bps"
        run(CLI + [mode, "source.bin", "target.bin", output, "--metadata", "metadata.bin"], directory)
        assert (directory / output).read_bytes().startswith(expected_header), f"{mode} changed metadata"
        image = f"flips-{mode}.bin"
        run([flips, "--apply", "--exact", output, "source.bin", image], directory)
        verify_file(directory / image, target)

    return {
        "sourceBytes": len(source),
        "targetBytes": len(target),
        "metadataBytes": len(metadata),
        "actions": counts,
        "targetSHA256": sha(target),
        "applyBlockSizes": blocks,
        "metadataByteExact": ["compose", "create", "create-linear"],
    }


def with_valid_patch_crc(fields):
    before_crc = b"BPS1" + fields + struct.pack("<II", 0, 0)
    return before_crc + struct.pack("<I", zlib.crc32(before_crc))


def width_and_bound_errors(directory):
    # Each patch has a correct trailing patch CRC so that the header reader is
    # what detects the offending field. These are MoonBPS rejection cases.
    empty_tail = wire_number(0) * 2
    cases = {
        "source-over-default-budget": (
            wire_number((1 << 34) + 1) + empty_tail,
            "source byte budget exceeded",
        ),
        "source-over-uint64": (
            wire_number(1 << 64) + empty_tail,
            "variable-length integer exceeds UInt64",
        ),
        "source-128bit-magnitude": (
            wire_number(1 << 127) + empty_tail,
            "variable-length integer exceeds UInt64",
        ),
        "unterminated-wide-source": (
            wire_number(1 << 127)[:-1],
            "unterminated variable-length integer",
        ),
    }
    for name, (fields, message) in cases.items():
        filename = directory / f"{name}.bps"
        filename.write_bytes(with_valid_patch_crc(fields))
        run(CLI + ["inspect", filename], directory, message)
    return {name: message for name, (_, message) in cases.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flips", type=Path, required=True, help="official Floating IPS executable")
    flips = parser.parse_args().flips.resolve(strict=True)
    out_root = ROOT / "work" / "spec-interop"
    out_root.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=out_root))
    report = {
        "flipsExecutableSHA256": sha(flips.read_bytes()),
        "supportedBoundaryVector": supported_vector(flips, directory),
        "moonbpsWidthAndBoundErrors": width_and_bound_errors(directory),
    }
    text = json.dumps(report, indent=2) + "\n"
    (directory / "report.json").write_text(text, encoding="utf-8", newline="\n")
    print(text, end="")
    print(f"Test artifacts: {directory}")


if __name__ == "__main__":
    main()
