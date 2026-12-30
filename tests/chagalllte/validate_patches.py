#!/usr/bin/env python3
"""Check the complete cc.sh patch list in disposable directories from project HEADs."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

REPO = Path(__file__).resolve().parents[2]


def run(args, **kwargs):
    return subprocess.run([str(x) for x in args], capture_output=True, **kwargs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tree', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--match-patch', action='append', default=[], help='also compare this patch’s final files with the working source')
    args = parser.parse_args()
    tree = args.tree.resolve()
    script = (REPO / 'cc.sh').read_text()
    marker = "done <<'CHAGALLLTE_BUILD_FIXES'"
    entries = [line.split() for line in script.split(marker, 1)[1].split('CHAGALLLTE_BUILD_FIXES', 1)[0].splitlines() if line.strip()]
    projects = {}
    report = []
    compare = set()
    with tempfile.TemporaryDirectory(prefix='chagalllte-patches-') as temp:
        for project, name in entries:
            patch = REPO / 'patches/chagalllte-build' / name
            paths = set()
            for line in patch.read_text().splitlines():
                if line.startswith(('--- a/', '+++ b/')):
                    paths.add(line[6:].split(chr(9), 1)[0])
            if name in args.match_patch:
                compare.update((project, path) for path in paths)
            if not paths:
                raise RuntimeError('No file paths: ' + name)
            if project not in projects:
                work = Path(temp) / project
                work.mkdir(parents=True)
                result = run(['git', 'init', '-q', work])
                if result.returncode:
                    raise RuntimeError(result.stderr.decode())
                projects[project] = (work, set())
            work, loaded = projects[project]
            for path in paths - loaded:
                relative = Path(path)
                if relative.is_absolute() or '..' in relative.parts:
                    raise RuntimeError('Unsafe patch path: ' + path)
                original = run(['git', '-C', tree / project, 'show', 'HEAD:' + path])
                if original.returncode == 0:
                    target = work / path
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(original.stdout)
                    mode = run(['git', '-C', tree / project, 'ls-tree', 'HEAD', '--', path]).stdout
                    if mode.startswith(b'100755'):
                        target.chmod(0o755)
                elif run(['git', '-C', tree / project, 'rev-parse', '--verify', 'HEAD']).returncode:
                    raise RuntimeError('Missing project HEAD: ' + project)
                loaded.add(path)
            forward = run(['git', '-C', work, 'apply', '--check', patch])
            state = 'already present'
            if forward.returncode == 0:
                result = run(['git', '-C', work, 'apply', patch])
                if result.returncode:
                    raise RuntimeError(result.stderr.decode())
                state = 'applied'
            reverse = run(['git', '-C', work, 'apply', '--reverse', '--check', patch])
            success = reverse.returncode == 0
            report.append({'project': project, 'patch': name, 'state': state if success else 'conflict', 'pass': success})
            print(('PASS' if success else 'FAIL') + ' ' + name + ' (' + report[-1]['state'] + ')')
            if not success:
                print(forward.stderr.decode() + reverse.stderr.decode())
                break
        if len(report) == len(entries) and all(row['pass'] for row in report):
            # Exercise the installer's already-applied check after the full list,
            # including any context changed by later patches.
            for project, name in entries:
                patch = REPO / 'patches/chagalllte-build' / name
                work = projects[project][0]
                result = run(['git', '-C', work, 'apply', '--reverse', '--check', patch])
                if result.returncode:
                    raise RuntimeError('Repeat-install conflict: ' + name + ': ' + result.stderr.decode())
            # Run the actual dispatcher again and ensure it preserves every
            # reconstructed file, including patches consisting only of additions.
            shim = Path(temp) / 'dispatcher'
            shim.mkdir()
            (shim / 'patches').symlink_to(REPO / 'patches', target_is_directory=True)
            start = script.index('apply_chagalllte_build_fixes() (')
            end = script.index('# Android 17 no longer', start)
            (shim / 'cc.sh').write_text(script[start:end] + chr(10) + 'apply_chagalllte_build_fixes' + chr(10))
            def snapshot():
                return {(project, path): (work / path).read_bytes() if (work / path).exists() else None
                        for project, (work, paths) in projects.items() for path in paths}
            initial = snapshot()
            result = run(['bash', shim / 'cc.sh'], cwd=temp)
            if result.returncode or snapshot() != initial:
                raise RuntimeError('Dispatcher repeat installation changed files or failed: ' + result.stdout.decode() + result.stderr.decode())
            print('Actual dispatcher repeat installation preserved all files')
            for project, path in sorted(compare):
                if (projects[project][0] / path).read_bytes() != (tree / project / path).read_bytes():
                    raise RuntimeError('Working source differs from packaged patch: ' + project + '/' + path)
            print('Repeat-install checks passed; ' + str(len(compare)) + ' files match working source')
    if args.output:
        args.output.write_text(json.dumps(report, indent=2) + chr(10))
    success = len(report) == len(entries) and all(row['pass'] for row in report)
    print(str(sum(row['pass'] for row in report)) + '/' + str(len(entries)) + ' patches passed')
    return 0 if success else 1


if __name__ == '__main__':
    raise SystemExit(main())
