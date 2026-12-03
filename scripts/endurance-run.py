#!/usr/bin/env python3
"""Run Sift's opt-in, wall-clock XCTest against explicitly public/generated mono 16-kHz speech."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[1]
CACHE = Path.home() / 'Library/Caches/Sift/Validation-20261203'
MODEL = 'openai_whisper-large-v3-v20240930_626MB'
TEST = 'SiftAppTests.LocalEnduranceIntegrationTests/testWallClockPublicPCM'


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--mode', required=True, choices=['recording-only', 'captions'])
    parser.add_argument('--seconds', required=True, type=int, help='Actual feed duration, e.g. 300 or 7200')
    parser.add_argument('--interval', default=5, type=int, help='Metric interval in seconds (acceptance heartbeat caps at 5s)')
    parser.add_argument('--ko', type=Path, default=CACHE / 'fleurs/ko-example.wav', help='Public/generated Korean speech')
    parser.add_argument('--en', type=Path, default=CACHE / 'fleurs/en-example.wav', help='Public/generated English speech')
    parser.add_argument('--model', default=MODEL)
    parser.add_argument('--models', type=Path, default=Path.home() / 'Library/Application Support/Sift/Models')
    parser.add_argument('--output', type=Path, required=True, help='New, dedicated run directory')
    parser.add_argument('--configuration', choices=['debug', 'release'], default='release')
    parser.add_argument('--skip-build', action='store_true', help='Reuse the prebuilt test binary for matched measurements')
    args = parser.parse_args()
    if not (1 <= args.seconds <= 86400 and 1 <= args.interval <= 600):
        parser.error('Seconds must be in 1...86400 and interval in 1...600')
    if not args.model.isascii() or not all(c.isalnum() or c in '_-' for c in args.model) or not args.model:
        parser.error('Invalid model ID')
    ko, en, models, output = [p.expanduser().resolve() for p in [args.ko, args.en, args.models, args.output]]
    if not ko.is_file() or not en.is_file():
        parser.error('Both public/generated WAV fixtures are required')
    if args.mode == 'captions' and not (models / args.model).is_dir():
        parser.error('The selected model must already be installed')
    if output.exists():
        parser.error('Output directory already exists. Choose a new path')
    if not args.skip_build:
        subprocess.run(['swift', 'build', '-c', args.configuration, '--build-tests', '--disable-automatic-resolution', '-Xswiftc', '-enable-testing'], cwd=ROOT, check=True)
    bin_path = Path(subprocess.check_output(['swift', 'build', '-c', args.configuration, '--show-bin-path'], cwd=ROOT, text=True).strip())
    bundle = bin_path / 'SiftAppTests.xctest'
    exe = bundle / 'Contents/MacOS/SiftAppTests'
    if not exe.is_file():
        parser.error('Missing test bundle. Run without --skip-build once')
    output.mkdir(parents=True, mode=0o700)
    reserve = 128_000 * args.seconds + 256_000_000  # Two PCM originals plus AAC, manifests and working margin.
    if shutil.disk_usage(output).free < reserve:
        parser.error(f'The output volume needs at least {reserve} available bytes')
    inputs = dict(mode=args.mode, seconds=args.seconds, interval=args.interval, ko=str(ko), en=str(en),
                  models=str(models), model=args.model, output=str(output), opt_in=1)
    env = {k: os.environ[k] for k in ['HOME', 'PATH', 'TMPDIR', 'LANG', 'LC_ALL', 'DEVELOPER_DIR'] if k in os.environ}
    env.update({'SIFT_ENDURANCE_' + k.upper(): str(v) for k, v in inputs.items()})
    metadata = dict(inputs, configuration=args.configuration, bundle_sha256=sha256(exe),
                    git_head=subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
                    capture_kind='paced_fixture_pcm_two_tracks', test=TEST, ko_sha256=sha256(ko), en_sha256=sha256(en))
    (output / 'run.json').write_text(json.dumps(metadata, indent=2, sort_keys=True) + '\n')
    print(f'{args.mode} | {args.seconds}s wall clock | {output}', flush=True)
    started = time.monotonic()
    with (output / 'xctest.log').open('wb') as log:
        result = subprocess.run(['xcrun', 'xctest', '-XCTest', TEST, str(bundle)], env=env, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
    event_file = output / 'events.jsonl'
    events = [json.loads(line) for line in event_file.read_text().splitlines()] if event_file.exists() else []
    complete = len(events) > 0 and events[-1]['event'] == 'audit_complete'
    setup = next((event for event in events if event['event'] == 'setup'), {})
    acceptance = setup.get('acceptance')
    current_profile = setup.get('validation_profile') == 'm5-fleurs-v2' and bool(acceptance)
    passed = result.returncode == 0 and complete and current_profile
    summary = {'passed': passed, 'xctest_exit_code': result.returncode, 'completed_artifact_audit': complete,
               'whole_test_wall_s': time.monotonic() - started, 'events': len(events),
               'validation_profile': setup.get('validation_profile'), 'acceptance': acceptance}
    (output / 'result.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(json.dumps(summary, sort_keys=True), flush=True)
    if not passed:
        print(f'See {output / "xctest.log"}', file=sys.stderr)
    return 0 if passed else 1


if __name__ == '__main__':
    sys.exit(main())
