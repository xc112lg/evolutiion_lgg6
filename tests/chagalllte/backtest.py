#!/usr/bin/env python3
"""Run host regressions against patched source and pre-patch git HEAD.

Uses actual source functions/classes with host adapters for Android types and
HAL/ION system calls. This does not replace an Android cross-build or boot test.
"""
import argparse
import json
from pathlib import Path
import re
import resource
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent

def command(args, **kwargs):
    return subprocess.run([str(a) for a in args], text=True, capture_output=True, **kwargs)

def source(tree, project, file, before=False):
    if before:
        result = command(['git', '-C', tree / project, 'show', 'HEAD:' + file])
        if result.returncode:
            raise RuntimeError(result.stderr)
        return result.stdout
    return (tree / project / file).read_text()

def function(text, name):
    match = re.search(r'^[^\n]*\b' + re.escape(name) + r'\([^;]*?\)\s*\{.*?^\}', text, re.M | re.S)
    if not match:
        raise RuntimeError('Cannot extract ' + name)
    return match[0]

def setter(text):
    start = text.index('static C2R setIonUsage(')
    opening = text.index('{', start)
    depth = 1
    for end in range(opening + 1, len(text)):
        depth += (text[end] == '{') - (text[end] == '}')
        if depth == 0:
            return text[start:end+1]
    raise RuntimeError('Cannot extract setIonUsage')

def no_core():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tree', type=Path, help='Android source root')
    parser.add_argument('--before', action='store_true', help='use pre-patch git HEAD for regression backtests')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    tree = args.tree.resolve()
    report = []
    with tempfile.TemporaryDirectory(prefix='chagalllte-backtest-') as temporary:
        work = Path(temporary)
        (work / 'log').mkdir()
        (work / 'log/log.h').write_text('#define ALOGE(...) test_log(__VA_ARGS__)\n')
        projects = [
            ('codec2_libion', 'frameworks/av', 'media/codec2/libion_legacy/ion.c', 'media/codec2/libion_legacy'),
            ('platform_libion', 'system/memory/libion', 'ion_legacy.c', ''),
        ]
        executables = []
        for name, project, file, headers in projects:
            path = work / (name + '.c')
            path.write_text(source(tree, project, file, args.before))
            include = tree / project / headers
            public = include / ('include_legacy' if project == 'system/memory/libion' else 'include')
            executable = work / name
            result = command(['cc', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-function',
                              '-I'+str(work), '-I'+str(public), '-I'+str(include/'kernel-headers'),
                              '-DSOURCE="'+str(path)+'"', HERE/'ion_legacy_test.c', '-o', executable])
            if result.returncode:
                raise RuntimeError(name + ': ' + result.stderr)
            executables.append((name, executable, ['probe_log','probe_retry','ioctl_errno','map_failure','map_success','invalid_output'],
                                {'probe_log','probe_retry','ioctl_errno','map_failure'}))
        codec = source(tree, 'frameworks/av', 'media/codec2/vndk/C2AllocatorIon.cpp', args.before)
        impl = codec[codec.index('class C2AllocationIon::Impl {'):codec.index('class C2AllocationIon::ImplV2')]
        factory = source(tree, 'frameworks/av', 'media/libaudiohal/FactoryHal.cpp', args.before)
        store = source(tree, 'frameworks/av', 'media/codec2/vndk/C2Store.cpp', args.before)
        hwc = source(tree, 'hardware/samsung_slsi/exynos', 'libhwc/ExynosHWC.cpp', args.before)
        cpp = [
            ('ion_usage_platform', 'ion_usage_test.cpp', setter(store), 'ion_usage_cases.cpp',
             ['configured','default'], {'configured'}),
            ('ion_usage_apex', 'ion_usage_test.cpp', '#define __ANDROID_APEX__\n'+setter(store),
             'ion_usage_cases.cpp', ['configured','default'], set()),
            ('codec2_ion', 'codec2_ion_test.cpp', impl, 'codec2_ion_cases.cpp',
             ['opaque_handle','invalid_range','overflow','failed_allocation','shared_fd','concurrent_maps'],
             {'opaque_handle','invalid_range','failed_allocation','shared_fd','concurrent_maps'}),
            ('audio_factory', 'audio_factory_test.cpp', function(factory,'createHalService')+'\n'+function(factory,'createPreferredImpl'),
             'audio_factory_cases.cpp', ['newest','null_factory_fallback','missing_library_fallback','shared_version','all_unavailable','all_null'],
             {'null_factory_fallback','missing_library_fallback','shared_version','all_null'}),
            ('vsync', 'vsync_test.cpp', function(hwc,'handle_vsync_event'), 'vsync_cases.cpp',
             ['valid','null_callback','null_procs','invalid_timestamp','empty'], {'null_callback','invalid_timestamp','empty'}),
        ]
        for name, prelude, body, cases_file, cases, regressions in cpp:
            path = work / (name+'.cpp')
            path.write_text((HERE/prelude).read_text()+'\n'+body+'\n'+(HERE/cases_file).read_text())
            executable = work / name
            result = command(['c++','-std=c++17','-pthread','-Wall','-Wextra','-Werror','-Wno-unused-parameter',path,'-o',executable])
            if result.returncode:
                raise RuntimeError(name+': '+result.stderr)
            executables.append((name,executable,cases,regressions))
        for name, executable, cases, regressions in executables:
            for case in cases:
                # Deliberate concurrency on unpatched code is nondeterministic;
                # shared_fd already deterministically covers its removed cache.
                if args.before and name=='codec2_ion' and case=='concurrent_maps':
                    continue
                result = command([executable,case], timeout=20, preexec_fn=no_core)
                expected_failure = args.before and case in regressions
                success = (result.returncode!=0) if expected_failure else (result.returncode==0)
                report.append({'suite':name,'case':case,'expected_failure':expected_failure,
                               'exit_code':result.returncode,'pass':success,'stderr':result.stderr.strip()})
                print(('PASS' if success else 'FAIL')+' '+name+'/'+case+
                      (' (pre-patch defect reproduced)' if expected_failure else ''))
    if args.output:
        args.output.write_text(json.dumps(report, indent=2)+'\n')
    count = sum(x['pass'] for x in report)
    print(f'{count}/{len(report)} checks passed')
    return 0 if count == len(report) else 1

if __name__=='__main__':
    raise SystemExit(main())
