#!/usr/bin/env python3
"""Play an explicitly prepared public fixture at natural speed and log each cycle."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import time


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--audio', type=Path, required=True)
    p.add_argument('--cycles', type=int, default=121)
    p.add_argument('--output', type=Path, required=True)
    args = p.parse_args()
    audio = args.audio.expanduser().resolve()
    allowed = (Path.home() / 'Library/Caches/Sift/Validation-20261203').resolve()
    if allowed not in audio.parents or not audio.is_file() or not 1 <= args.cycles <= 1440:
        p.error('Expected an explicitly prepared public cache fixture and 1...1440 cycles')
    digest = hashlib.sha256(audio.read_bytes()).hexdigest()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open('x') as out:
        for index in range(args.cycles):
            event = dict(cycle=index, start_unix_s=time.time(), start_monotonic_s=time.monotonic(), sha256=digest)
            out.write(json.dumps(dict(event, event='start')) + '\n'); out.flush()
            result = subprocess.run(['/usr/bin/afplay', str(audio)])
            out.write(json.dumps(dict(event, event='end', end_unix_s=time.time(),
                                      end_monotonic_s=time.monotonic(), exit_code=result.returncode)) + '\n'); out.flush()
            if result.returncode:
                raise RuntimeError('Public fixture playback failed')


if __name__ == '__main__':
    main()
