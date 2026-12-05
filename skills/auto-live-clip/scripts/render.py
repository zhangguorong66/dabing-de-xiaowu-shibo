"""Export timestamped clips and SRT captions from a JSON edit plan."""
import argparse
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile


def seconds(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError("timestamps must be numbers")
    if not math.isfinite(value) or value < 0:
        raise ValueError("timestamps must be finite and nonnegative")
    return float(value)


def interval(row, limit):
    start, end = seconds(row["start"]), seconds(row["end"])
    if not start < end <= limit:
        raise ValueError(f"invalid range {start}–{end} (source duration {limit})")
    return start, end


def timestamp(ms):
    hours, rest = divmod(ms, 3600000)
    minutes, rest = divmod(rest, 60000)
    second, millis = divmod(rest, 1000)
    return f"{hours:02}:{minutes:02}:{second:02},{millis:03}"


def captions_for(ranges, captions):
    def format_ms(value):
        return round(value * 1000)

    offset = 0
    cues = []
    for start, end in ranges:
        for left, right, text in captions:
            if left >= start - 0.001 and right <= end + 0.001:
                first = format_ms(offset + max(0, left - start))
                last = format_ms(offset + min(end, right) - start)
                if last > first:
                    cues.append((first, last, text))
        offset += end - start
    return "\n\n".join(
        f"{number}\n{timestamp(a)} --> {timestamp(b)}\n{text}"
        for number, (a, b, text) in enumerate(cues, 1)
    ) + ("\n" if cues else "")


def probe(binary, source):
    output = subprocess.check_output([
        binary, "-v", "error", "-show_entries", "format=duration:stream=codec_type",
        "-of", "json", str(source),
    ], text=True)
    return json.loads(output)


def export(source, ranges, srt, output, args):
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        command = [args.ffmpeg, "-v", "error", "-nostdin", "-n"]
        for start, end in ranges:
            command += ["-ss", str(start), "-t", str(end - start), "-i", str(source)]
        work = Path(folder)
        (work / "caption.srt").write_text(srt, encoding="utf-8")
        soft = bool(srt) and args.captions == "selectable"
        if soft:
            command += ["-f", "srt", "-i", "caption.srt"]
        video = (
            "scale=1080:1920:force_original_aspect_ratio=decrease:"
            "force_divisible_by=2,pad=1080:1920:(ow-iw)/2:(oh-ih)/2"
            if args.vertical else "pad=ceil(iw/2)*2:ceil(ih/2)*2"
        )
        filters = []
        for index in range(len(ranges)):
            filters += [
                f"[{index}:v:0]{video},setsar=1,fps=30,format=yuv420p,setpts=PTS-STARTPTS[v{index}]",
                f"[{index}:a:0]aresample=48000,asetpts=PTS-STARTPTS[a{index}]",
            ]
        inputs = "".join(f"[v{i}][a{i}]" for i in range(len(ranges)))
        filters.append(f"{inputs}concat=n={len(ranges)}:v=1:a=1[vc][audio]")
        burn = bool(srt) and args.captions == "burn"
        if burn:
            filters.append("[vc]subtitles=caption.srt:force_style='MarginV=27'[video]")
        command += ["-filter_complex", ";".join(filters), "-map",
                    "[video]" if burn else "[vc]", "-map", "[audio]",
                    "-c:v", "libx264", "-preset", "fast", "-crf", "20",
                    "-c:a", "aac", "-b:a", "160k"]
        if soft:
            command += ["-map", f"{len(ranges)}:s:0", "-c:s", "mov_text",
                        "-disposition:s:0", "default"]
        tmp = work / "clip.mp4"
        command += ["-movflags", "+faststart", tmp.name]
        subprocess.run(command, cwd=work, check=True)
        result = probe(args.ffprobe, tmp)
        types = {stream["codec_type"] for stream in result["streams"]}
        expected = {"video", "audio", "subtitle"} if soft else {"video", "audio"}
        duration = float(result["format"]["duration"])
        planned = sum(end - start for start, end in ranges)
        if not expected <= types or abs(duration - planned) > 0.2:
            raise ValueError(f"export check failed ({types}, {duration:.3f}s vs {planned:.3f}s)")
        os.link(tmp, output)
        if srt:
            os.link(work / "caption.srt", output.with_suffix(".srt"))
        return duration


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("plan", type=Path)
    parser.add_argument("output_directory", type=Path)
    parser.add_argument("--vertical", action="store_true", help="Fit to a 1080×1920 canvas")
    parser.add_argument("--captions", choices=("selectable", "burn"), default="selectable")
    parser.add_argument("--ffmpeg", default="ffmpeg")
    parser.add_argument("--ffprobe", default="ffprobe")
    args = parser.parse_args()

    try:
        source = args.source.resolve(strict=True)
        output_directory = args.output_directory.resolve()
        media = probe(args.ffprobe, source)
        if not {"video", "audio"} <= {stream["codec_type"] for stream in media["streams"]}:
            raise ValueError("source must contain video and audio")
        limit = float(media["format"]["duration"])
        plan = json.loads(args.plan.read_text(encoding="utf-8"))
        if not plan["clips"]:
            raise ValueError("no clips in edit plan")
        jobs = []
        ids = set()
        for clip in plan["clips"]:
            slug = clip["id"]
            if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", slug) or slug in ids:
                raise ValueError(f"invalid or duplicate clip id: {slug!r}")
            ids.add(slug)
            ranges = [interval(row, limit) for row in clip["ranges"]]
            if not ranges or any(end - start < 0.25 for start, end in ranges):
                raise ValueError(f"{slug}: ranges must be at least 0.25 seconds")
            captions = sorted(
                (*interval(row, limit), row["text"].strip())
                for row in clip.get("captions", []) if row["text"].strip()
            )
            if any(left[1] > right[0] for left, right in zip(captions, captions[1:])):
                raise ValueError(f"{slug}: captions overlap")
            subtitle = captions_for(ranges, captions)
            if captions and not subtitle:
                raise ValueError(f"{slug}: no captions inside its ranges")
            output = output_directory / (slug + ".mp4")
            if output.exists() or output.with_suffix(".srt").exists():
                raise ValueError(f"output already exists: {output}")
            jobs.append((ranges, subtitle, output))
        output_directory.mkdir(parents=True, exist_ok=True)
        for ranges, subtitle, output in jobs:
            duration = export(source, ranges, subtitle, output, args)
            print(f"{output} ({duration:.2f}s)")
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Error: {error}\n")


if __name__ == "__main__":
    main()
