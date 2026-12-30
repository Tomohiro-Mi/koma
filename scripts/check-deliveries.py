#!/usr/bin/env python3
"""Cross-check Koma's synthetic 48-frame deliveries with an independent demuxer and decoder."""
import json
import pathlib
import subprocess
import sys

base = pathlib.Path(sys.argv[1])
expected = {
    'h264': ('h264', 'aac'), 'hevc': ('hevc', 'aac'), 'alpha': ('hevc', 'aac'),
    'prores': ('prores', 'pcm_s24le'), 'dnxhr': ('dnxhd', 'pcm_s24le'),
    'dnxhrmov': ('dnxhd', 'pcm_s24le'), 'xdcam': ('mpeg2video', 'pcm_s24le'),
    'av1': ('av1', 'aac'), 'webm': ('vp9', 'opus'), 'gif': ('gif', None),
    'aac': (None, 'aac'), 'wav': (None, 'pcm_s24le'), 'aiff': (None, 'pcm_s24be'),
    'flac': (None, 'flac'), 'mp3': (None, 'mp3'), 'opus': (None, 'opus'),
}
embedded = {'h264', 'hevc', 'alpha', 'prores', 'dnxhrmov', 'av1', 'webm'}

def probe(path):
    return json.loads(subprocess.check_output([
        'ffprobe', '-v', 'error', '-show_streams', '-show_format', '-show_chapters',
        '-of', 'json', '-protocol_whitelist', 'file', str(path)
    ]))

def ffmpeg(file, *args):
    return subprocess.check_output(['ffmpeg', '-nostdin', '-v', 'error', '-xerror',
        '-threads', '2', '-protocol_whitelist', 'file', '-i', str(file), *args], timeout=80)

def qc(kind):
    folder = base / kind
    assert (folder / 'QC-timeline.csv').is_file()
    return json.loads((folder / 'QC-output.json').read_bytes())

for kind, (video, audio) in expected.items():
    output = next((base / kind).glob('Master.*'))
    data = probe(output)
    report = qc(kind)
    bytype = {s['codec_type']: s for s in data['streams']}
    assert bytype.get('video', {}).get('codec_name') == video, (kind, video)
    assert bytype.get('audio', {}).get('codec_name') == audio, (kind, audio)
    assert abs(float(data['format']['duration']) - 1.6) < 0.08, (kind, data['format'])
    if video:
        assert report['frames'] == (24 if kind == 'gif' else 48), (kind, report)
        if kind in ('dnxhr', 'dnxhrmov'):
            assert bytype['video']['profile'].upper() == 'DNXHR HQX'
            assert bytype['video']['pix_fmt'] == 'yuv422p10le'
        if kind in ('dnxhrmov', 'xdcam', 'av1'):
            assert bytype['video']['avg_frame_rate'] == '30000/1001'
        if kind in ('dnxhrmov', 'xdcam', 'alpha', 'dnxhr', 'prores'):
            tc = data['format'].get('tags', {}).get('timecode') or bytype['video'].get('tags', {}).get('timecode')
            expected_tc = '01:00:00;06' if kind in ('dnxhrmov', 'xdcam') else '01:00:00:06'
            assert tc == expected_tc, (kind, tc)
    if audio:
        assert report['audioRate'] == 48000 and report['audioChannels'] == 2, kind
        assert -25 < report['lufs'] < -5 and -24 < report['truePeak'] < 0, (kind, report)
    if kind in embedded:
        texts = [s for s in data['streams'] if s['codec_type'] == 'subtitle']
        assert report['subtitleTracks'] == 2 and [s['tags']['language'] for s in texts] == ['jpn', 'eng'], kind
        assert [c['tags']['title'] for c in data['chapters']] == ['章A', '章B'], kind
        assert abs(float(data['chapters'][1]['start_time']) - 0.8) <= 0.01, kind
        for j, phrase in enumerate(('最初の字幕', 'Second channel')):
            extracted = ffmpeg(output, '-map', f'0:s:{j}', '-f', 'srt', '-').decode()
            assert phrase in extracted, (kind, extracted[:100])
    if kind == 'alpha':
        # A base-layer-only HEVC decoder may reject Apple's layered alpha stream.
        assert report['check'] == 'AVFoundation'
        ffmpeg(output, '-map', '0:a', '-f', 'null', '-')
    else:
        ffmpeg(output, '-map', '0:v?', '-map', '0:a?', '-f', 'null', '-')
    print('Koma: verified', kind, video, audio, flush=True)
images = base / 'images' / 'Frames'
assert qc('images')['frames'] == 2
assert len(list(images.glob('*.png'))) == 2
assert abs(float(probe(images / 'Mix.wav')['format']['duration']) - 2/30) < 0.0001
for image in images.glob('*.png'):
    assert probe(image)['streams'][0]['pix_fmt'] == 'rgba64be'
hls = base / 'hls' / 'HLS'
assert len(list(hls.glob('v*/index.m3u8'))) == 2 and abs(qc('hls')['seconds'] - 1.6) < 0.01
for seg in hls.glob('v*/*.ts'):
    ffmpeg(seg, '-map', '0:v', '-map', '0:a', '-f', 'null', '-')
print('Koma: 18 delivery configurations checked, including PNG16 and two HLS renditions.')
