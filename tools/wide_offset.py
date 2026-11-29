"""Optional end-to-end test of the CLI's >4 GiB file offsets."""

import argparse
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import tempfile
import time
import zlib

from interop import CLI, ROOT, command, read_json, sha, signed_offset, wire_number


OFFSET = (1 << 32) + 12_345
PAYLOAD = b"MoonBPS UInt64 file range proof.\0\xff"
BLOCK_BYTES = 1 << 20


def zero_prefix_crc(length: int, suffix: bytes) -> int:
    zeros = bytes(BLOCK_BYTES)
    digest = 0
    while length > 0:
        take = min(length, len(zeros))
        digest = zlib.crc32(zeros[:take], digest)
        length -= take
    return zlib.crc32(suffix, digest)


def make_sparse_source(filename: Path) -> None:
    filename.touch(exist_ok=False)
    if os.name == "nt":
        result = subprocess.run(
            ["fsutil", "sparse", "setflag", str(filename)],
            capture_output=True,
            check=False,
        )
        is_sparse = filename.stat().st_file_attributes & stat.FILE_ATTRIBUTE_SPARSE_FILE
        if result.returncode != 0 or not is_sparse:
            raise RuntimeError("could not set the Windows sparse-file flag; use an NTFS volume")
    elif os.name != "posix":
        raise RuntimeError("test requires Windows sparse files or a POSIX filesystem with holes")

    with filename.open("r+b") as stream:
        if os.name == "posix":
            # Check hole support with a tiny probe before attempting a >4 GiB seek.
            stream.seek(BLOCK_BYTES)
            stream.write(b"\0")
            stream.flush()
            os.fsync(stream.fileno())
            blocks = getattr(os.fstat(stream.fileno()), "st_blocks", None)
            if blocks is None or blocks * 512 >= BLOCK_BYTES // 2:
                raise RuntimeError("filesystem did not store the small test file sparsely")
            stream.truncate(0)
        stream.seek(OFFSET)
        stream.write(PAYLOAD)

    if filename.stat().st_size != OFFSET + len(PAYLOAD):
        raise RuntimeError("unexpected sparse source size")
    with filename.open("rb") as stream:
        stream.seek(OFFSET & 0xFFFFFFFF)
        if stream.read(len(PAYLOAD)) != bytes(len(PAYLOAD)):
            raise RuntimeError("32-bit-truncated offset did not read the expected zero hole")
        stream.seek(OFFSET)
        if stream.read(len(PAYLOAD)) != PAYLOAD:
            raise RuntimeError("64-bit source offset did not contain the expected bytes")


def main() -> None:
    argparse.ArgumentParser(
        description=(
            "Optional MoonBPS CLI regression for a SourceCopy starting beyond 4 GiB. "
            "Build the Node binding first with moon build --target js --release."
        ),
        epilog=(
            "Verified with Node.js 24. Requires a sparse-capable filesystem "
            "(NTFS plus fsutil on Windows). The logical source is just over 4 GiB "
            "and the test scans all of it for CRC-32. The zero prefix is a hole; "
            "the artifacts in work/wide-offset occupy only a few allocated blocks."
        ),
    ).parse_args()

    work = ROOT / "work" / "wide-offset"
    if work.resolve() != work:
        raise RuntimeError("the ignored work directory must stay at work/wide-offset")
    work.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-", dir=work))
    source = run / "source.bin"
    patch = run / "source-copy.bps"
    target = run / "target.bin"
    make_sparse_source(source)

    source_crc = zero_prefix_crc(OFFSET, PAYLOAD)
    target_crc = zlib.crc32(PAYLOAD)
    source_size = OFFSET + len(PAYLOAD)
    sizes = (source_size, len(PAYLOAD), 0)
    header = b"BPS1" + b"".join(map(wire_number, sizes))
    source_copy = command(2, len(PAYLOAD)) + signed_offset(OFFSET)
    body = header + source_copy + struct.pack("<II", source_crc, target_crc)
    patch_crc = zlib.crc32(body)
    patch.write_bytes(body + struct.pack("<I", patch_crc))

    inspection = read_json([*CLI, "inspect", patch], ROOT)
    if inspection["sourceBytes"] != str(source_size) or inspection["sourceCRC32"] != f"0x{source_crc:08x}":
        raise RuntimeError("CLI inspection did not preserve the independently encoded source metadata")
    if inspection["actions"] != {
        "sourceRead": 0, "targetRead": 0, "sourceCopy": 1, "targetCopy": 0
    } or inspection["patchCRC32"] != f"0x{patch_crc:08x}":
        raise RuntimeError("CLI did not recognize the independent SourceCopy descriptor")

    start = time.perf_counter()
    subprocess.run(
        [*CLI, "apply", str(patch), str(source), str(target), "--block-size", str(BLOCK_BYTES)],
        cwd=ROOT,
        check=True,
    )
    seconds = round(time.perf_counter() - start, 2)
    restored = target.read_bytes()
    digest = sha(restored)
    if restored != PAYLOAD or digest != sha(PAYLOAD):
        raise RuntimeError("CLI output did not match the bytes at the 64-bit source offset")

    evidence = {
        "sourceBytes": source_size,
        "sourceCopyOffset": OFFSET,
        "targetBytes": len(restored),
        "patchBytes": patch.stat().st_size,
        "sourceCRC32": f"0x{source_crc:08x}",
        "targetSHA256": digest,
        "applyBlockBytes": BLOCK_BYTES,
        "applySeconds": seconds,
    }
    report = json.dumps(evidence, indent=2)
    (run / "result.json").write_text(report + "\n", encoding="utf-8", newline="\n")
    print(report)
    print(f"Artifacts: {run}")


if __name__ == "__main__":
    main()
