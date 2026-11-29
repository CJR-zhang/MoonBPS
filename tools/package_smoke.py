"""Package MoonBPS and run a separate Wasm module against the unpacked library."""

import re
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]

CONSUMER = r"""fn smoke() -> Unit raise @bps.BpsError {
  let source = b"field assets v1: abcabcabc"
  let target = b"field assets v2: xyzxyzxyz"
  let wire = @bps.create(source[:], target[:])
  let patch = @bps.parse(wire)
  guard @bps.apply(patch, source, block_bytes=5) == target else {
    abort("package consumer could not restore the expected bytes")
  }
  let view = @bps.open_view(patch, @bps.Source::from_bytes(source))
  guard view.read({ offset: 17UL, length: 6 }) == b"xyzxyz" else {
    abort("package consumer could not preview the expected window")
  }
  view.verify_target(window_bytes=4)
}

fn main {
  smoke() catch {
    error => abort(error.message())
  }
  println("MoonBPS package consumer passed on wasm")
}
"""


def manifest_field(manifest, name):
    declaration = re.search(rf'^{name}\s*=\s*"([^"\n]+)"', manifest, re.MULTILINE)
    if declaration is None:
        raise SystemExit(f"Package manifest is missing its {name} declaration")
    return declaration.group(1)


def main():
    work = ROOT / "work"
    if work.resolve().parent != ROOT:
        raise SystemExit("Package scratch directory must resolve inside the repository")
    work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="package-smoke-", dir=work) as scratch:
        workspace = Path(scratch)
        build = workspace / "pack-build"
        subprocess.run(
            ["moon", "package", "--frozen", "--target-dir", str(build)],
            cwd=ROOT,
            check=True,
        )
        archives = sorted((build / "publish").glob("*.zip"))
        if len(archives) != 1:
            raise SystemExit(f"Expected one MoonBit archive, found {len(archives)}")

        library = workspace / "library"
        with ZipFile(archives[0]) as archive:
            files = {member.filename for member in archive.infolist() if not member.is_dir()}
            required = {"LICENSE", "moon.mod", "moon.pkg"}
            if missing := required - files:
                raise SystemExit(f"Package archive is missing {sorted(missing)}")
            for member in archive.namelist():
                parts = member.lower().split("/")
                if any(part in {"work", "_build", ".git"} for part in parts):
                    raise SystemExit(f"Package archive contains an internal path: {member}")
            archive.extractall(library)
        print(f"Verified {archives[0].name}: {len(files)} files, including LICENSE", flush=True)

        manifest = (library / "moon.mod").read_text(encoding="utf-8")
        name = manifest_field(manifest, "name")
        version = manifest_field(manifest, "version")
        (workspace / "moon.work").write_text(
            'members = ["library", "consumer"]\n', encoding="utf-8"
        )
        consumer = workspace / "consumer"
        consumer.mkdir()
        (consumer / "moon.mod").write_text(
            f'name = "local-test/moonbps-consumer"\n'
            f'preferred_target = "wasm"\n'
            f'import {{\n  "{name}@{version}"\n}}\n',
            encoding="utf-8",
        )
        (consumer / "moon.pkg").write_text(
            f'import {{\n  "{name}" @bps,\n}}\n\n'
            'pkgtype(kind: "executable")\n',
            encoding="utf-8",
        )
        (consumer / "main.mbt").write_text(CONSUMER, encoding="utf-8")
        subprocess.run(
            ["moon", "run", ".", "--target", "wasm", "--deny-warn"],
            cwd=consumer,
            check=True,
        )


if __name__ == "__main__":
    main()
