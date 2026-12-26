"""Render selected, paired device reports. This does not record a release pass."""
import argparse
import json
from pathlib import Path

if __package__:
    from . import sweep
else:
    import sweep

LABELS = {'lan': 'LAN', 'iroh': 'Iroh', 'conestRelay': 'Conest relay',
          'nostr': 'Nostr', 'deltaChat': 'Email', 'matrix': 'Matrix',
          'xmpp': 'XMPP', 'tor': 'Tor', 'bitchat': 'Bluetooth mesh',
          'reticulum': 'Reticulum', 'meshtastic': 'Meshtastic', 'meshCore': 'MeshCore',
          'telegram': 'Telegram', 'discord': 'Discord', 'optical': 'Optical'}
BULK = {'lan', 'iroh', 'conestRelay', 'tor', 'optical'}
COLUMNS = ('routes', 'direct_text', 'group_text', 'direct_file', 'group_file',
           'direct_interactions', 'group_interactions', 'calls')
STATUS = {'failed': 'Failed', 'untested': 'Unverified', 'slow': 'Slow', 'passed': 'Works'}
PHASES = ('routes', 'messages', 'contacts', 'interactions', 'files', 'burst', 'calls')


def cell(route, column, observations):
    entries = [v for k, v in observations if k == column or
               (column.endswith('_file') and k.startswith(column + '_'))]
    if not entries:
        if column.endswith('_file') and route not in BULK:
            return 'N/A'
        return 'Pending'
    # Never let a successful repeat hide a failure in the same report.
    for state, label in STATUS.items():
        if any(v['status'] == state for v in entries):
            return label
    return 'Unverified'


def render(runs, *, simulated=False):
    by_route = {kind: [] for kind in LABELS}
    rows, skipped = [], 0
    build = None
    for route, phase, folder in runs:
        if route not in sweep.ROUTES or phase not in PHASES:
            raise ValueError('Unknown transport or scenario')
        summary = sweep.evaluate(folder, phase, route)
        if not summary['operations']:
            skipped += 1
            continue
        # The evaluator has already required three reports on the same build.
        revision = json.loads((Path(folder) / 'linux.json').read_bytes())['build']
        if build is not None and build != revision:
            raise ValueError('Use separate tables for different builds')
        build = revision
        for key, op in summary['operations'].items():
            if summary['issues'] and op['status'] != 'failed':
                op = dict(op, status='untested')
            by_route[route].append((key, op))
            # Only controlled names and numeric counts enter the output.
            amount = f"{op['matched']}/{op['expected']}"
            confirmations = f"{op['confirmed']}/{op['expected']}"
            goodput = op.get('confirmed_mib_per_second_p50')
            stats = (op['p50_ms'], op['p95_ms'], op['limit_ms'], goodput)
            cells = [LABELS[route], phase, key.replace('_', ' '), STATUS[op['status']],
                     amount, confirmations, *('—' if v is None else str(v) for v in stats)]
            rows.append('| ' + ' | '.join(cells) + ' |')
    heading = 'Synthetic rehearsal' if simulated else 'Selected device runs'
    lines = [f'# {heading}', '',
             'This table cannot qualify a release. Pending means no matching evidence. '
             'N/A identifies transports outside the current file policy. '
             'Works covers the listed checks only. An absent time limit means no speed verdict.',
             '', '| Route | Probe | Text | Group text | Files | Group files | Actions | Group actions | Calls |',
             '|---|---|---|---|---|---|---|---|---|']
    for route, label in LABELS.items():
        lines.append('| ' + ' | '.join([label] + [cell(route, column, by_route[route])
                                                  for column in COLUMNS]) + ' |')
    lines.extend(['', f'Incomplete or mismatched runs excluded from totals — {skipped}.', '',
                  '## Evidence', '',
                  'File rates include receipt time. Large-file results need a separate matched LAN throughput comparison.',
                  '', '| Route | Scenario | Check | Result | Matched | Confirmed | p50 ms | p95 ms | Limit ms | Median MiB/s |',
                  '|---|---|---|---|---:|---:|---:|---:|---:|---:|', *rows])
    return '\n'.join(lines) + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run', nargs=3, action='append', metavar=('ROUTE', 'PHASE', 'DIRECTORY'), required=True)
    parser.add_argument('--synthetic', action='store_true', help='Mark the table as a simulation')
    args = parser.parse_args()
    print(render(args.run, simulated=args.synthetic), end='')


if __name__ == '__main__':
    main()
