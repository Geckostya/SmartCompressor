#!/usr/bin/env python3
"""Owned AVC color fixtures for color_vui_regression_test.dart (FFmpeg CLI only).

No FFmpeg runtime is linked into the application. The optional private input is
copied only to the explicitly supplied local output directory, never embedded.
"""
import argparse
import base64
import json
from pathlib import Path
import shutil
import struct
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--ffmpeg', default='ffmpeg')
    parser.add_argument('--private-input', type=Path)
    parser.add_argument('--hevc-control', type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    def run(*parts):
        subprocess.run([args.ffmpeg, '-hide_banner', '-loglevel', 'error', '-y', *map(str, parts)],
                       check=True, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))

    cases = []
    headers = {}
    for name, primary, matrix, full, reject in [
        ('pal-limited', 'bt470bg', 'bt470bg', False, False),
        ('pal-full', 'bt470bg', 'bt470bg', True, True),
        ('bt709', 'bt709', 'bt709', False, False),
        ('ntsc', 'smpte170m', 'smpte170m', False, True),
        ('unknown-matrix', 'bt470bg', 'bt709', False, True),
    ]:
        path = args.out / (name + '.mp4')
        run('-f', 'lavfi', '-i', 'smptebars=size=320x180:rate=30:duration=2',
            '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=44100:duration=2',
            '-c:v', 'libx264', '-threads', '1', '-profile:v', 'high', '-pix_fmt', 'yuv420p',
            '-bf', '0', '-g', '30', '-color_primaries', primary, '-color_trc', 'smpte170m',
            '-colorspace', matrix, '-color_range', 'pc' if full else 'tv',
            '-x264-params', f'colorprim={primary}:transfer=smpte170m:colormatrix={matrix}:fullrange={"on" if full else "off"}',
            '-c:a', 'aac', '-b:a', '96k', '-movflags', '+faststart', path)
        data = bytearray(path.read_bytes())
        at = data.find(b'colr')
        if at > 0:
            # A free atom keeps offsets unchanged; color must come from VUI.
            data[at:at + 4] = b'free'
            path.write_bytes(data)
        annex = args.out / (name + '.h264')
        run('-i', path, '-map', '0:v:0', '-c', 'copy', '-bsf:v', 'h264_mp4toannexb',
            '-frames:v', '1', '-f', 'h264', annex)
        nals = annex.read_bytes().replace(b'\0\0\0\1', b'\0\0\1').split(b'\0\0\1')
        sps = next(n for n in nals if n and n[0] & 31 == 7)
        headers[name] = base64.b64encode(b'\0\0\0\1' + sps).decode()
        annex.unlink()
        cases.append(dict(name=name, file=path.name, reject=reject, keep=True))
    def atom(kind, body):
        return struct.pack('>I4s', len(body) + 8, kind) + body

    def boxes(data, start, end):
        while start < end:
            length, kind = struct.unpack_from('>I4s', data, start)
            assert length >= 8 and start + length <= end
            yield start, length, kind
            start += length

    def variant(name, capture=False, aspect=False, rotate=False):
        # Only the small owned fixture is loaded; private inputs use streaming copy.
        original = bytearray((args.out / 'pal-limited.mp4').read_bytes())

        def rewrite(body, kind):
            if kind in [b'moov', b'trak', b'mdia', b'minf', b'stbl']:
                children = b''.join(rewrite(body[p + 8:p + n], t) for p, n, t in boxes(body, 0, len(body)))
                if kind == b'moov' and capture:
                    location = b'+12.345600+023.456700/'
                    children += atom(b'udta', atom(b'\xa9xyz', struct.pack('>HH', len(location), 0) + location))
                return atom(kind, children)
            if kind == b'stsd':
                return atom(kind, body[:8] + b''.join(rewrite(body[p + 8:p + n], t) for p, n, t in boxes(body, 8, len(body))))
            if kind == b'avc1' and aspect:
                children = b''.join(atom(t, body[p + 8:p + n]) for p, n, t in boxes(body, 78, len(body)) if t != b'pasp')
                return atom(kind, body[:78] + children + atom(b'pasp', struct.pack('>II', 4, 3)))
            if kind in [b'mvhd', b'tkhd', b'mdhd']:
                body = bytearray(body)
                assert body[0] == 0
                if capture:
                    offset = 100 if kind == b'tkhd' else 200 if kind == b'mdhd' else 0
                    struct.pack_into('>II', body, 4, 3794890272 + offset, 3794890273 + offset)
                if kind == b'tkhd' and rotate:
                    struct.pack_into('>9i', body, 40, 0, 65536, 0, -65536, 0, 0, 0, 0, 1 << 30)
            return atom(kind, body)

        start, length, kind = next(b for b in boxes(original, 0, len(original)) if b[2] == b'moov')
        movie = rewrite(original[start + 8:start + length], kind)
        original[start + 4:start + 8] = b'free'
        (args.out / (name + '.mp4')).write_bytes(original + movie)

    variant('pal-tagged', capture=True)
    for keep in [True, False]:
        cases.append(dict(name='avc-metadata-' + ('on' if keep else 'off'), file='pal-tagged.mp4', keep=keep))
    run('-f', 'lavfi', '-i', 'smptebars=size=320x180:rate=30:duration=1', '-an',
        '-c:v', 'libx264', '-threads', '1', '-pix_fmt', 'yuv420p',
        '-x264-params', 'colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc',
        '-movflags', '+faststart', args.out / 'hdr-avc.mp4')
    run('-i', args.out / 'pal-limited.mp4', '-map', '0:v', '-map', '0:a', '-map', '0:a',
        '-c', 'copy', args.out / 'extra-track.mp4')
    cases += [dict(name='hdr-rejected', file='hdr-avc.mp4', expectedError='unsupported_media'),
              dict(name='extra-track-rejected', file='extra-track.mp4', expectedError='unsupported_media')]
    for name, rotate in [('landscape-aspect', False), ('rotated-aspect', True)]:
        variant(name, aspect=True, rotate=rotate)
        cases.append(dict(name=name, file=name + '.mp4', keep=True))
    if args.hevc_control:
        shutil.copyfile(args.hevc_control, args.out / 'hevc-tagged.mp4')
        for keep in [True, False]:
            cases.append(dict(name='hevc-metadata-' + ('on' if keep else 'off'), file='hevc-tagged.mp4', keep=keep))
    if args.private_input:
        shutil.copyfile(args.private_input, args.out / 'private-input.mp4')
        cases.append(dict(name='private-avc', file='private-input.mp4', keep=True))
    (args.out / 'manifest.json').write_text(json.dumps(cases, indent=2), encoding='utf-8')
    (args.out / 'synthetic-sps.json').write_text(json.dumps(headers, indent=2), encoding='utf-8')


if __name__ == '__main__':
    main()
