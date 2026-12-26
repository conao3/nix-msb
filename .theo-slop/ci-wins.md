# CI execution time

One measured opportunity on the S1 failure path. Verified savings on successful runs are 0 s. Queue time is excluded. No workflow or action lock change.

## Detect an early launcher exit

The sandbox-launch check runs tests/tty-interrupt.py under timeout 60. If the launcher exits while the test waits for a file, the 30 s polling deadline still runs to completion. In a temporary copy, the following guard inside the wait_for loop before the deadline check detects the child exit.

```python
result, status = os.waitpid(pid, os.WNOHANG)
if result:
    sys.exit(f"launcher exited with {os.waitstatus_to_exitcode(status)} before {path}")
```

The baseline median is 31.173524 s across ten standalone failures. The guarded runs take 1.117, 1.085 and 1.106 s (median 1.106 s). All three fail with test status 1 and identify launcher status 130 before ints. The difference is **30.067524 s per affected invocation** in this VM. The S1 control with explicit return 0 and the guard passes in 2.155 s. The observation windows and victim sleeps remain intact. These are component measurements without Nix or a hosted runner.

## Workflow review

- .github/workflows/ci.yml has one Ubuntu job with a 20-minute timeout and ref-based cancellation of superseded runs. Both action references are release tags listed in actions.lock.
- Flake checks and four example builds specify two cores and --max-jobs 1. The workflow has no explicit persistent Nix store cache. Normal Nix substitution is available subject to runner configuration. No Cargo step or source compilation of CI tools appears. The bundled package fetches binaries.
- The two pre-built image targets cover distinct flat and layered formats. The four aarch64 evaluations address different attributes. Example flakes share a nixpkgs revision distinct from the root lock. Repeated invocation alone does not establish duplicate builds.
- No measured savings are assigned to changing concurrency, batching evaluations, adding caches or increasing jobs. Nix is unavailable for execution comparisons.
