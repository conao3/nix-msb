# Stage 1 audit

Base `68db1cc169e3d5f3877d335a4b8445b13ebfa7e4`. All six findings await independent review. No deletion is recommended at this stage.

Full source and test coverage includes flake.nix, all three example flake.nix files, lib/{build-sandbox,default,validate}.nix, lib/launch.sh, pkgs/{microsandbox.nix,update.sh}, tests/default.nix and tests/tty-interrupt.py. The workflow and lock files provide CI and dependency context.

## S1  Terminal INT can end the launcher early

`lib/launch.sh:69-70,95` (bug)

With Bash 5.2.37 and errexit, INT sent to the launcher during wait enters the terminal branch. The trace goes from bare return to cleanup with status 130 before the stub sees Ctrl-C. This removes the live rootfs. Only changing line 70 to return 0 in a temporary copy passes three controls (2.263, 2.288, 2.300 s). Verify under the pinned Nix Bash before changing either trap path.

## S2  CLI parsing can pass on timeout

`tests/default.nix:892-904` (weak assertion)

usage_error discards every exit status. For valid combinations, an empty log after timeout 124 satisfies the absence of Usage:. Distinguish a parser success followed by a known runtime failure from a timeout or unexpected exit. The conflicting flags provide a meaningful negative control.

## S3  Config fallback repeats a failed tar lookup

`lib/build-sandbox.nix:177-179` (duplicate work)

For Config equal to config.json the first two names are identical. If the archive stores ./config.json, both scans miss before the third succeeds. For ./config.json the first and third are identical. Preserve both distinct spellings.

## S4  Two builders decode the same manifest

`lib/build-sandbox.nix:168-175,245-252` (duplicate logic)

Both branches check existence, resolve manifest.json, apply validateManifestJq and read Config with a NUL delimiter. A common reader could preserve diagnostics. Keep selective extraction separate from full unpacking.

## S5  Two signal burst drivers differ only in inputs

`tests/default.nix:828-854` (duplicate logic)

Both start a launcher, await readiness, send up to 30 TERM signals, wait and check cleanup. Parameterize the command and expected status while retaining both zero and nonzero cases and the accepted 143. The first comment overlooks 143.

## S6  Terminal observer uses two one-second windows

`tests/tty-interrupt.py:32,39` (fixed delay)

The parent waits after direct INT and again after the first recorded Ctrl-C to catch delayed or duplicate delivery. A passing run includes 2 s of observation. Preserve both negative checks unless the stub can acknowledge processing deterministically. Child sleeps and bounded readiness polling are excluded.

## Other categories

No unconditional passes, redundant wrappers, dead legacy paths or pure code-restatement comments identified. The validation helpers check messages and evaluation behavior. The repeated null-option comments document a contract across two phases. Signal victims remain outside the delay findings.

## Reproduce S1

Run with Python 3 from the repository root on Linux. The fixture uses local Bash, a minimal directory tree and the repository stub. The explicit /count-int command bypasses the need for a generated commandArgs file. The timings include Python startup. Each iteration requires its temporary rootfs to be absent after exit.

```python
from pathlib import Path
import os
import subprocess
import tempfile
import time

repo = Path.cwd()
stub = (repo / "tests/default.nix").read_text().split('Bin "msb" ' + "''")[1].split("  '';")[0]
launcher = """rootfs="$PWD/root"
tmpTemplate=msb-fixture-XXXXXX
runFlags=(--pull never)
""" + (repo / "lib/launch.sh").read_text()

with tempfile.TemporaryDirectory() as d:
    os.chdir(d)
    for path in ["root/etc/passwd", "root/first dir/first.txt", "root/first dir/second.txt"]:
        f = Path(path)
        f.parent.mkdir(exist_ok=True, parents=True)
        f.touch()
    for name, script in [("msb", stub), ("fixture-launch", launcher)]:
        Path(name).write_text("#!/bin/bash\nset -euo pipefail\n" + script)
        Path(name).chmod(0o755)
    os.environ.update(NIX_MSB_TEST=d, TMPDIR=d, PATH=d + ":" + os.environ["PATH"])
    for i in range(10):
        Path("ready").unlink(missing_ok=True)
        start = time.perf_counter()
        result = subprocess.run(["timeout", "60", "python3", repo / "tests/tty-interrupt.py",
                                 "./fixture-launch", "/count-int"])
        print(round(time.perf_counter() - start, 6), result.returncode, flush=True)
        assert not Path(Path("rootfs").read_text().strip()).exists()
```
