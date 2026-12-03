#!/usr/bin/env python3
"""Observe an explicitly isolated native validation library; never use the default library."""
import argparse
import json
from pathlib import Path
import time


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--library', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--seconds', type=int, default=7500)
    args = p.parse_args()
    library = args.library.expanduser().resolve()
    allowed = (Path.home() / 'Library/Caches/Sift/Validation-20261203').resolve()
    if allowed not in library.parents or not 1 <= args.seconds <= 86400:
        p.error('Only an isolated Validation-20261203 cache library is accepted')
    args.output.mkdir(parents=True, exist_ok=False)
    start = time.monotonic()
    next_snapshot = 0
    with (args.output / 'checkpoints.jsonl').open('x') as out:
        while time.monotonic() - start < args.seconds:
            elapsed = time.monotonic() - start
            files = sorted((library / 'recordings').glob('*/recording.json'))
            if len(files) > 1:
                raise RuntimeError('Expected only the dedicated validation recording')
            event = dict(unix_s=time.time(), monitor_elapsed_s=elapsed)
            if files:
                try:
                    raw = files[0].read_bytes()
                    doc = json.loads(raw)
                    segments = doc.get('segments', [])
                    event.update(recording_id=doc.get('id'), status=doc.get('status'),
                                 duration_s=doc.get('duration'), rows=len(segments),
                                 latest_end_s=max((s['end'] for s in segments), default=0),
                                 last_error=doc.get('lastError'), warnings=doc.get('transcriptionWarnings', []),
                                 pending_from_s=doc.get('pendingLocalFinalizationFrom'),
                                 manifest_bytes=len(raw),
                                 original_bytes={f.name: f.stat().st_size for f in files[0].parent.glob('*.caf')})
                    if elapsed >= next_snapshot:
                        (args.output / f'checkpoint-{int(elapsed):05d}.json').write_bytes(raw)
                        next_snapshot = elapsed + 60
                except (FileNotFoundError, json.JSONDecodeError) as error:
                    event['observation_error'] = str(error)
            out.write(json.dumps(event, separators=(',', ':')) + '\n')
            out.flush()
            time.sleep(min(5, max(0, args.seconds - (time.monotonic() - start))))


if __name__ == '__main__':
    main()
