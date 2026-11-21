#!/usr/bin/env python3
"""Generate synthetic Android compatibility inputs. FFmpeg is a test tool."""
import argparse
import json
from pathlib import Path
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--ffmpeg", default="ffmpeg")
    args = parser.parse_args()
    subprocess.run([
        sys.executable, str(Path(__file__).with_name("generate-color-vui-review.py")),
        "--out", str(args.out), "--ffmpeg", args.ffmpeg,
    ], check=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    manifest = args.out / "manifest.json"
    cases = json.loads(manifest.read_text(encoding="utf-8"))
    for case in cases:
        if case["name"] == "ntsc":
            case.update(reject=False, optionalDeviceErrors=["video_color_changed"])
        if case["name"] == "pal-full":
            case.update(reject=False, conversion="full-to-limited", optionalDeviceErrors=["video_color_changed"])

    def make(name, extension, *options, conversion=None, keep=False, optional_device_errors=()):
        file = f"{name}.{extension}"
        subprocess.run([
            args.ffmpeg, "-hide_banner", "-loglevel", "error", "-y",
            *map(str, options), str(args.out / file),
        ], check=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        cases.append(dict(name=name, file=file, keep=keep, conversion=conversion,
                          optionalDeviceErrors=optional_device_errors))

    # Motion and three audio onsets allow independent timestamp/offset checks.
    motion = ("-f", "lavfi", "-i", "testsrc2=s=320x240:r=30:d=3",
              "-f", "lavfi", "-i", "aevalsrc=if(lt(mod(t\\,1)\\,0.25)\\,0.7*sin(2*PI*880*t)\\,0):s=48000:d=3")
    avc = ("-c:v", "libx264", "-threads", "2", "-crf", "12", "-pix_fmt", "yuv420p")
    hevc = ("-c:v", "libx265", "-crf", "12")
    hevc_sdr = ("-x265-params", "pools=1:frame-threads=1:log-level=error:colorprim=bt709:transfer=bt709:colormatrix=bt709:range=limited")
    sdr = ("-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv")
    capture = ("-metadata", "creation_time=2024-03-04T05:06:07Z", "-metadata", "location=+00.5000+000.5000/")
    make("mobile-avc", "mp4", *motion, *avc, *sdr, "-c:a", "aac", "-b:a", "192k", *capture, keep=True)
    make("mobile-hevc", "mp4", *motion, *hevc, *hevc_sdr, "-pix_fmt", "yuv420p", *sdr, "-c:a", "aac", *capture, keep=True)
    cases.append(dict(name="hevc-metadata-on", file="mobile-hevc.mp4", keep=True))
    cases.append(dict(name="hevc-metadata-off", file="mobile-hevc.mp4", keep=False))
    make("iphone-hevc-aac", "mov", "-i", args.out / "mobile-hevc.mp4", "-c", "copy", "-tag:v", "hvc1", *capture, keep=True)
    make("mov-pcm", "mov", *motion, *avc, *sdr, "-c:a", "pcm_s16le", *capture, keep=True)
    make("webm-vp9-opus", "webm", *motion, "-c:v", "libvpx-vp9", "-threads", "2", "-crf", "12",
         "-b:v", "0", *sdr, "-c:a", "libopus", "-b:a", "160k",
         "-bsf:v", "vp9_metadata=color_space=bt709:color_range=tv", keep=True, conversion="bt709-defaults")
    make("vfr", "mp4", *motion, "-vf", "select='if(lt(t,1.5),1,not(mod(n,3)))'",
         "-fps_mode", "vfr", *avc, *sdr, "-c:a", "aac")
    for name, transfer in [("hdr-pq", "smpte2084"), ("hdr-hlg", "arib-std-b67")]:
        ramp = "nullsrc=s=320x240:r=30:d=2,format=yuv420p10le,geq=lum='64+floor(X/W*8)*105':cb=512:cr=512"
        x265 = f"pools=1:frame-threads=1:log-level=error:colorprim=bt2020:transfer={transfer}:colormatrix=bt2020nc:range=limited"
        make(name, "mp4", "-f", "lavfi", "-i", ramp, *hevc, "-x265-params", x265, "-pix_fmt", "yuv420p10le",
             "-color_primaries", "bt2020", "-color_trc", transfer, "-colorspace", "bt2020nc",
             "-color_range", "tv", "-tag:v", "hvc1", conversion="hdr-to-sdr",
             optional_device_errors=("hdr_conversion_unavailable",))
    make("full-ramp", "mp4", "-f", "lavfi", "-i",
         "nullsrc=s=320x240:r=30:d=2,format=yuv420p,geq=lum='floor(X/W*8)*36':cb=128:cr=128",
         *avc, "-x264-params", "colorprim=bt709:transfer=bt709:colormatrix=bt709:fullrange=on",
         "-color_range", "pc", conversion="full-to-limited", optional_device_errors=("video_color_changed",))
    make("avc-aac-3gp", "3gp", "-i", args.out / "mobile-avc.mp4", "-c", "copy", "-map_metadata", "-1")
    make("mkv-avc-aac", "mkv", "-i", args.out / "mobile-avc.mp4", "-c", "copy", "-map_metadata", "-1")
    cases[-1]["optionalConversions"] = ["bt709-defaults"]
    manifest.write_text(json.dumps(cases, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
