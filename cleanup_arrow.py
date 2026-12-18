#!/usr/bin/env python3
"""Stop repo sync first. Preview with python3 cleanup_arrow.py."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
mode = parser.add_mutually_exclusive_group()
mode.add_argument('--move', action='store_true', help='move into a private recovery folder')
mode.add_argument('--delete', action='store_true', help='move then permanently erase after confirmation')
parser.add_argument('--metadata', action='store_true', help='include the entire ~/.repo directory')
args = parser.parse_args()
home = Path.home().resolve()
meta = home / '.repo'
if home == Path('/') or meta.is_symlink() or not meta.is_dir():
    parser.error('Expected a real ~/.repo directory. No changes made.')
os.chdir(home)
try:
    origin = subprocess.check_output(['git', 'config', '--file', str(meta/'manifests.git/config'),
                                      '--get', 'remote.origin.url'], text=True).strip()
    if not re.fullmatch(r'(?:(?:https?|ssh|git)://)?(?:git@)?github\.com[/:]ArrowOS-HK/android_manifest(?:\.git)?/?', origin, re.I):
        parser.error('The manifest origin is not ArrowOS-HK/android_manifest.')
    manifest = ET.fromstring(subprocess.check_output(['repo', 'manifest', '-o', '-']))
except (OSError, subprocess.CalledProcessError, ET.ParseError) as err:
    parser.error(f'Cannot read the local manifest. Check git and repo installation. {err}')

def safe(name):
    path = Path(name)
    return (bool(path.parts) and not path.is_absolute()
            and all(not part.startswith('.') for part in path.parts)
            and all(not p.is_symlink() for p in path.parents))

projects, files, skipped = set(), set(), set()
for project in manifest.findall('project'):
    name = project.get('path') or project.attrib['name']
    p = Path(name)
    if not safe(name):
        skipped.add(p)
        continue
    if not os.path.lexists(p):
        continue
    git = p/'.git'
    expected = meta/'projects'/(name + '.git')
    if (p.is_symlink() or not p.is_dir() or not expected.is_dir()
            or not (expected/'HEAD').is_file()
            or not (git.resolve() == expected.resolve() or
                    (git.is_dir() and not git.is_symlink() and (git/"config").is_file()
                     and (git/"config").samefile(expected/"config")) or
                    (git.is_file() and not git.is_symlink() and git.stat().st_size < 4096
                     and git.read_text().strip().startswith('gitdir: ')
                     and (p/git.read_text().strip()[8:]).resolve() == expected.resolve()))):
        skipped.add(p)
        continue
    projects.add(p)
    for item in project:
        if item.tag not in ('linkfile', 'copyfile') or not safe(item.attrib['dest']):
            continue
        dest = Path(item.attrib['dest'])
        src = p/item.attrib['src']
        if not os.path.lexists(dest):
            continue
        if item.tag == 'linkfile' and dest.is_symlink() and dest.resolve() == src.resolve():
            files.add(dest)
        elif (item.tag == 'copyfile' and not dest.is_symlink() and dest.is_file()
              and src.is_file() and dest.stat().st_size == src.stat().st_size < 10000000
              and dest.read_bytes() == src.read_bytes()):
            files.add(dest)
        else:
            skipped.add(dest)

# Never move a parent containing a rejected project or destination.
blocked = {parent for path in skipped for parent in path.parents}
skipped.update(projects & blocked)
projects -= skipped
targets = sorted(p for p in (files | projects) - skipped
                 if not projects.intersection(p.parents))
if args.metadata:
    if skipped or not projects:
        parser.error('Refusing to include .repo with skipped paths or no verified projects. Retry without --metadata.')
    targets.append(Path('.repo'))
for p in sorted(skipped):
    print('SKIP', repr(str(p)))
for p in targets:
    print('TARGET', repr(str(home/p)))
print(f'{len(targets)} targets, {len(skipped)} skipped. Includes ALL contents of targeted directories.')
if not targets or not (args.move or args.delete):
    print('Preview only. Use --move for recovery or --delete for permanent removal.')
    raise SystemExit
if input('Stop sync first. Type MOVE to relocate these paths: ') != 'MOVE':
    raise SystemExit('Cancelled.')
backup = Path(tempfile.mkdtemp(prefix='.arrow-recovery-', dir=home))
print('Recovery folder:', backup, flush=True)
for p in targets:
    out = backup/p
    out.parent.mkdir(parents=True, exist_ok=True)
    p.rename(out)
if args.delete and input('Type DELETE to permanently erase the recovery folder: ') == 'DELETE':
    shutil.rmtree(backup)
    print('Deleted.')
else:
    print('Kept recovery folder:', backup)
