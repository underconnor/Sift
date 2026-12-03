#!/usr/bin/env python3
"""Record explicitly scoped process counters and rootless whole-machine power.

Pass a preinstalled macmon executable. This script never installs services, changes
power settings, inspects other process names, or estimates battery life.
"""
import argparse
import json
from pathlib import Path
import subprocess
import time

FIELDS = ('timestamp', 'cpu_power', 'gpu_power', 'ane_power', 'chip_power',
          'ram_power', 'dcs_power', 'sys_power', 'dc_in_power', 'display_power',
          'battery_percent', 'battery_charging', 'battery_plugged', 'temp', 'memory')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--macmon', type=Path, required=True)
    p.add_argument('--probe', type=Path, required=True)
    p.add_argument('--pid', type=int)
    p.add_argument('--events', type=Path, help='Endurance events.jsonl; selects only its reported test PID')
    p.add_argument('--seconds', type=int, required=True,
                   help='Number of one-second sampling intervals; actual timestamps determine duration')
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--phase', required=True)
    p.add_argument('--power-source', choices=('ac', 'battery'), help='Reject samples from an unexpected power source')
    args = p.parse_args()
    if not 1 <= args.seconds <= 86400 or (args.pid is not None and args.pid <= 0):
        p.error('Invalid duration or PID')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    selected = args.pid
    identity = None
    identity_changed = False
    invalid_reasons = set()
    previous_clock = None
    previous_power = None
    sample_count = 0
    started = time.monotonic()
    command = [str(args.macmon), 'pipe', '-i', '1000', '-s', str(args.seconds)]
    # Exclusive create prevents accidental destruction of earlier evidence.
    with args.output.open('x') as out, args.output.with_suffix('.stderr').open('x') as err:
        child = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=err, text=True)
        try:
            for line in child.stdout:
                sample_count += 1
                measured = time.monotonic()
                civil = time.time()
                raw = json.loads(line)
                if previous_clock and abs((civil - previous_clock[0]) - (measured - previous_clock[1])) > 1:
                    invalid_reasons.add('suspend_or_wall_clock_change')
                previous_clock = (civil, measured)
                power = (raw.get('battery_plugged'), raw.get('battery_charging'))
                if previous_power and power != previous_power:
                    invalid_reasons.add('power_state_changed')
                previous_power = power
                if args.power_source and power[0] != (args.power_source == 'ac'):
                    invalid_reasons.add('unexpected_power_source')
                if selected is None and args.events and args.events.exists():
                    for event in args.events.read_text().splitlines():
                        try:
                            selected = json.loads(event).get('pid')
                        except json.JSONDecodeError:
                            continue
                        if selected:
                            break
                process = None
                if selected:
                    result = subprocess.run([str(args.probe), str(selected)], capture_output=True, text=True, check=True)
                    process = json.loads(result.stdout)
                    if process.get('available'):
                        if identity is None:
                            identity = process['start_ticks']
                        elif process['start_ticks'] != identity:
                            identity_changed = True
                            process = {'available': False, 'pid_reused': True, 'pid': selected}
                record = dict(phase=args.phase, elapsed_s=measured - started, monotonic_s=measured,
                              unix_s=civil, system={k: raw.get(k) for k in FIELDS}, process=process,
                              invalid_reasons=sorted(invalid_reasons))
                out.write(json.dumps(record, separators=(',', ':')) + '\n')
                out.flush()
            if child.wait() != 0:
                raise RuntimeError('Power sampler failed; inspect stderr')
            if sample_count != args.seconds:
                raise RuntimeError('Power sampler returned an incomplete sample series')
            if identity_changed:
                raise RuntimeError('Selected process identity changed; invalidate this measurement')
            if invalid_reasons:
                raise RuntimeError('Invalid measurement: ' + ', '.join(sorted(invalid_reasons)))
        finally:
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=10)


if __name__ == '__main__':
    main()
