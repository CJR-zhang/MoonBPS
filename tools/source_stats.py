"""Count meaningful MoonBit lines in the tracked working tree."""

from pathlib import Path
import subprocess


def main():
    root = Path(__file__).resolve().parents[1]
    tracked = subprocess.check_output(
        ["git", "ls-files", "-z", "--", "*.mbt"], cwd=root,
    ).decode("utf-8").split("\0")
    runtime = tests = 0
    for relative in filter(None, tracked):
        path = root / relative
        lines = path.read_text(encoding="utf-8").splitlines()
        effective = sum(bool(line.strip()) and not line.lstrip().startswith("//") for line in lines)
        if path.name.endswith(("_wbtest.mbt", "_test.mbt")):
            tests += effective
        else:
            runtime += effective
    print(f"MoonBit implementation and example: {runtime}")
    print(f"MoonBit tests: {tests}")
    print(f"Total effective MoonBit lines: {runtime + tests}")


if __name__ == "__main__":
    main()
