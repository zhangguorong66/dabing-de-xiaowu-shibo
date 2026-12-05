"""Create a timestamped transcript for local editorial selection."""
import argparse
import json
from pathlib import Path

from faster_whisper import WhisperModel


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--model", default="small")
    parser.add_argument("--language", default=None, help="e.g. zh, en; default detects")
    args = parser.parse_args()
    if not args.source.is_file():
        parser.error(f"source does not exist: {args.source}")
    if args.output.exists():
        parser.error(f"output already exists: {args.output}")

    model = WhisperModel(args.model, device="cpu", compute_type="int8")
    segments, info = model.transcribe(
        str(args.source), language=args.language, vad_filter=True,
        condition_on_previous_text=False,
    )
    transcript = {
        "language": info.language,
        "segments": [
            {"start": round(part.start, 3), "end": round(part.end, 3), "text": part.text.strip()}
            for part in segments if part.text.strip()
        ],
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("x", encoding="utf-8") as output:
        json.dump(transcript, output, ensure_ascii=False, indent=2)
        output.write("\n")


if __name__ == "__main__":
    main()
