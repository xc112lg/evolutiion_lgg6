Run from the Android source root, with this repository checked out as
evolutiion_lgg6. Apply the dispatcher's patches before the patched-source test.
The C and C++ host compilers and Python 3 are required.

~~~sh
python3 evolutiion_lgg6/tests/chagalllte/validate_patches.py "$PWD"
python3 evolutiion_lgg6/tests/chagalllte/backtest.py "$PWD" --before
python3 evolutiion_lgg6/tests/chagalllte/backtest.py "$PWD"
~~~

The patch validator reconstructs affected files from each project's Git HEAD in
disposable directories, applies the complete cc.sh patch list in order, and
checks reverse application both immediately and after the entire list. It also
runs the actual dispatcher on the patched scratch tree and verifies every file
stays unchanged. It accepts
already-applied patches and leaves the source tree untouched. The repeatable
option --match-patch NAME also compares that patch's resulting files with the
working source. Use this for new patches to confirm packaging matches the tested
source.

The backtest compiles actual source functions/classes with host adapters for
Android types and mock HAL/ION syscalls. The Codec2 shared-buffer test uses real
host file mappings, including eight threads performing 100 map/unmap cycles each.
It covers both libion copies, Codec2 range/lifetime handling, platform/APEX ION
properties, audio HAL selection/fallback, and vsync callback/timestamp guards.

Before mode reads project HEADs. On the recorded unpatched revisions, known
regressions must fail and unchanged behavior must pass. The old concurrent-map
case is skipped because its race is nondeterministic; the shared-fd case gives a
deterministic check of the removed mapping cache. Before mode is meaningful only
when HEAD still contains those defects. An assertion failure or signal is an
expected result for designated prepatch cases; patched cases must exit zero.

These are host regressions, not Android compilation, a kernel/SELinux policy
build, or device boot tests. Results and source revisions from December 30, 2026
are under results/2026-12-30. See ../../CHAGALLLTE-PATCH-STATUS.md for remaining
validation and crash investigations.
