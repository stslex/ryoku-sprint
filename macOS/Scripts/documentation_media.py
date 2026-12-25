"""Record Sprint Preview's test windows and encode WebP and MP4 for the GitHub guide."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
DESTINATION = ROOT / "docs" / "media"
STILLS = (
    "panel", "island-expanded",
    "review-light", "review-dark", "session-light", "session-dark",
    "overview-light", "overview-dark", "agents-light", "agents-dark",
)
RECORDINGS = ("panel", "progress", "island", "settings")


def encode(raw: Path, output: Path):
    output.mkdir(exist_ok=True)
    for name in STILLS:
        filename = "panel-still" if name == "panel" else name
        subprocess.run([
            "cwebp", "-quiet", "-lossless", "-m", "5", "-metadata", "none",
            raw / f"{name}.png", "-o", output / f"{filename}.webp",
        ], check=True)

    for name in RECORDINGS:
        directory = raw / name
        frames = (directory / "frames.txt").read_text().splitlines()
        if len(frames) < 2:
            raise RuntimeError(f"No motion captured for {name}")
        # Use the highest quality setting for the main loop and smaller files
        # for the extra walkthroughs. All encoders read the original Retina frames.
        quality = "100" if name == "panel" else "96"
        args = ["img2webp", "-loop", "0", "-sharp_yuv", "-lossy", "-q", quality, "-m", "5"]
        for frame in frames:
            image, duration = frame.split()
            args.extend(["-d", str(max(11, int(duration))), directory / image])
        subprocess.run([*args, "-o", output / f"{name}.webp"], check=True)

    subprocess.run([
        "swift", ROOT / "macOS/Scripts/documentation_movie.swift", raw / "panel", output / "Sprint.mp4",
    ], check=True)


def main():
    if "CI" in os.environ or "GITHUB_ACTIONS" in os.environ:
        raise SystemExit("Sprint Preview is local only.")
    if not all(shutil.which(command) for command in ("cwebp", "img2webp")):
        raise SystemExit("Install the WebP tools first (brew install webp).")
    with tempfile.TemporaryDirectory(prefix="sprint-docs-") as work:
        raw = Path(work)
        subprocess.run([
            "swift", "test", "--package-path", "macOS", "--scratch-path", "macOS/.build/preview",
            "--filter", "PanelPreviewTests.testDocumentationMedia",
        ], cwd=ROOT, env=dict(os.environ, SPRINT_MOCKS="1", SPRINT_MEDIA_DIR=work), check=True)
        output = raw / "encoded"
        encode(raw, output)
        DESTINATION.mkdir(exist_ok=True)
        for file in [*sorted(output.glob("*.webp")), output / "Sprint.mp4"]:
            shutil.copyfile(file, DESTINATION / file.name)
            print(f"{file.name}  {file.stat().st_size / 1024:.0f} KiB")


if __name__ == "__main__":
    main()
