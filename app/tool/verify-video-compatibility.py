#!/usr/bin/env python3
"""Independently decode and measure Android results pulled by the test harness."""
import argparse
from array import array
from fractions import Fraction
import json
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--ffmpeg", default="ffmpeg")
    parser.add_argument("--ffprobe", default="ffprobe")
    args = parser.parse_args()
    cases = json.loads((args.evidence / "manifest.json").read_text(encoding="utf-8"))
    reports = json.loads((args.evidence / "reports.json").read_text(encoding="utf-8"))

    def run(binary, *options):
        return subprocess.check_output([binary, "-v", "error", *map(str, options)],
                                       creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))

    def probe(path, *options):
        return json.loads(run(args.ffprobe, *options, "-of", "json", path))

    def pts(path):
        frames = probe(path, "-select_streams", "v:0", "-show_frames", "-show_entries",
                       "frame=best_effort_timestamp_time")["frames"]
        return [float(frame["best_effort_timestamp_time"]) for frame in frames]

    def video(streams):
        return next(stream for stream in streams if stream["codec_type"] == "video")

    def geometry(stream):
        width, height = stream["width"], stream["height"]
        aspect = Fraction(stream.get("sample_aspect_ratio", "1:1").replace(":", "/"))
        rotation = next((int(side["rotation"]) for side in stream.get("side_data_list", [])
                         if "rotation" in side), 0)
        return (height, width, 1 / aspect) if rotation % 180 else (width, height, aspect)

    def onsets(path):
        samples = array("h", run(args.ffmpeg, "-i", path, "-map", "0:a:0",
                                 "-f", "s16le", "-ac", "1", "-ar", "8000", "-"))
        audible = False
        result = []
        for i in range(0, len(samples) - 80, 80):
            window = samples[i:i + 80]
            next_audible = sum(sample * sample for sample in window) > 80 * 2048 ** 2
            if next_audible and not audible:
                result.append(i / 8000)
            audible = next_audible
        return result

    def rgb_frame(path):
        return run(args.ffmpeg, "-i", path, "-map", "0:v:0", "-frames:v", "1",
                   "-vf", "scale=160:90", "-pix_fmt", "rgb24", "-f", "rawvideo", "-")

    def range_patches(path):
        pixels = run(args.ffmpeg, "-i", path, "-map", "0:v:0", "-frames:v", "1",
                     "-pix_fmt", "yuv420p", "-f", "rawvideo", "-")
        return [pixels[120 * 320 + 20 + 40 * i] for i in range(8)]

    def verify(case, report):
        name = case["name"]
        if "error" in report or report.get("rejectedSafely"):
            error = report.get("error", "local_video_color_unsupported")
            assert (case.get("reject") and report.get("rejectedSafely") or
                    error == case.get("expectedError") or error in case.get("optionalDeviceErrors", ())), (name, error)
            return {"case": name, "rejected": error}
        assert not case.get("reject") and not case.get("expectedError"), name
        source = args.evidence / case["file"]
        output = args.evidence / f"{name}-output.mp4"
        run(args.ffmpeg, "-xerror", "-i", output, "-map", "0:v", "-map", "0:a?", "-f", "null", "-")
        before = probe(source, "-show_streams", "-show_format")
        after = probe(output, "-show_streams", "-show_format")
        assert geometry(video(before["streams"])) == geometry(video(after["streams"])), name
        assert len(before["streams"]) == len(after["streams"]), name
        old_pts, new_pts = pts(source), pts(output)
        assert len(old_pts) == len(new_pts) > 0, name
        drift = max(abs((x - old_pts[0]) - (y - new_pts[0])) for x, y in zip(old_pts, new_pts))
        assert drift < .04, (name, drift)
        duration = abs(float(before["format"]["duration"]) - float(after["format"]["duration"]))
        assert duration < .15, name
        stats = dict(case=name, bytes=[source.stat().st_size, output.stat().st_size],
                     frames=len(new_pts), durationDeltaMs=round(duration * 1000, 3),
                     maxVideoPtsDeltaMs=round(drift * 1000, 3))
        if name in {"mov-pcm", "webm-vp9-opus", "vfr", "mobile-avc", "mobile-hevc", "iphone-hevc-aac"}:
            orig, copy = onsets(source), onsets(output)
            assert len(orig) == len(copy) == 3, (name, orig, copy)
            shift = max(abs(x - y) for x, y in zip(orig, copy))
            assert shift <= .040001, (name, orig, copy)
            stats["maxAudioOnsetDeltaMs"] = round(shift * 1000, 3)
        if name == "full-ramp":
            orig, copy = range_patches(source), range_patches(output)
            assert orig[0] <= 2 and orig[-1] >= 250, orig
            expected = [16 + value * 219 / 255 for value in orig]
            assert max(abs(x - y) for x, y in zip(copy, expected)) < 9, (copy, expected)
            stats["decodedLuma"] = [orig, copy]
        if name in {"hdr-pq", "hdr-hlg"}:
            stream = video(after["streams"])
            assert stream["pix_fmt"] == "yuv420p" and stream["color_space"] == "bt709", stream
            copy = range_patches(output)
            assert all(8 <= v <= 241 for v in copy) and copy[0] <= 24 and len(set(copy)) >= 6, copy
            assert copy == sorted(copy), copy
            stats["decodedLuma"] = copy
        if name in {"pal-limited", "bt709", "ntsc", "landscape-aspect", "rotated-aspect"}:
            orig, copy = rgb_frame(source), rgb_frame(output)
            assert len(orig) == len(copy) == 160 * 90 * 3, name
            mae = sum(abs(x - y) for x, y in zip(orig, copy)) / len(orig)
            assert mae < 8, (name, mae)
            stats["rgbMeanAbsoluteError"] = round(mae, 3)
        if name == "ntsc":
            stream = video(after["streams"])
            assert stream["color_primaries"] == "smpte170m", stream
        if "metadata-" in name or name in {"mobile-avc", "mobile-hevc", "mov-pcm", "iphone-hevc-aac"}:
            old_tags = before["format"].get("tags", {})
            new_tags = after["format"].get("tags", {})
            for key in ["creation_time", "location"]:
                expected = old_tags.get(key) if case["keep"] else None
                assert new_tags.get(key) == expected, (name, key)
        return stats

    assert [case["name"] for case in cases] == [report["case"] for report in reports], "Incomplete device run"
    for case, report in zip(cases, reports):
        print(json.dumps(verify(case, report), ensure_ascii=True))


if __name__ == "__main__":
    main()
