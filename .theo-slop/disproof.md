# Stage 2 independent disproof

Auditor commit `a2b89225a1e4e29c3471f2fe2e00d6011bb076a5`

2 survived, 3 disproved, 1 vetoed. Counts cover S1 through S6.

Reviewed all six Stage 1 files and traced the overlay, buildSandbox outputs, flake checks and all three example consumers. No API removals. Nix was unavailable. PTY probes used the Stage 1 minimal rootfs, actual launcher body and stub with strict shell options. The upstream Bash 5.3.20 build used the source and 20 patch hashes verified against locked nixpkgs 1e69be93f90631933f1b6cb823bc985c152d2575. This was a local build outside Nix.

## S1 (survived) Terminal INT on Bash 5.2.37

With the repository stub ready on a PTY, I sent SIGINT to the launcher alone and separately tried a terminal Ctrl-C in a fresh run. After one second Bash 5.2.37 had exited 130 and removed the rootfs in both cases. Only Ctrl-C produced an INT record. The bare return in forward_signal runs from an interrupted wait under errexit. Bash 5.3 changed default return status in traps (CHANGES, POSIX interpretation 1602). On 5.3.20 both launchers stayed alive with the rootfs present and returned 25 on TERM. The unchanged tests/tty-interrupt.py passed three times in 2.141, 2.140 and 2.151 seconds with cleanup.

This is a version-specific compatibility bug. README.md:98-117,150 lets overlay users supply their own nixpkgs and promises terminal INT suppression. Limit any fix to an explicit successful return on that branch. Preserve pending signals, nonterminal forwarding, child status and cleanup. The evidence does not establish a failure of the locked flake.

## S2 (survived) CLI contract accepts an inconclusive run

I ran the usage_error function and both callers under strict Bash with a timeout stand-in. It printed Usage: and returned 2 for the conflict. For all four valid combinations it returned a silent 124, then 127 and 1 in separate trials. The entire block exited 0 each time. The conflict check establishes that grep can match help text. It cannot establish that the other invocations reached runtime.

Reject inconclusive results explicitly in the valid-case loop. A nonzero function result alone takes the passing branch of if usage_error. Preserve the conflict control and allow expected post-parse failure without KVM. Check diagnostics against the selected microsandbox package, which the overlay can replace.

## S3 (disproved) Config fallback performance

GNU tar returned 2, 2, 0 for config.json, config.json, ./config.json against a dotted member. The retry is real but conditional. Exact names succeed immediately. With a dotted Config and a bare member the second attempt succeeds. Explicit cmd and contents bypass archive command extraction entirely.

Keep both spellings for pre-built images. The tar-only lower bound is 1.319664x. No qualifying speedup or incorrect command was demonstrated.

## S4 (disproved) Shared manifest reader

commandJson selectively extracts metadata for launch and inspect. rootfs unpacks the full archive and consumes Layers even with an explicit cmd. These are separate derivations. Both already use archiveHelpers and validateManifestJq. The negative archive tests at tests/default.nix:627-680 exercise rootfs diagnostics.

Extracting a function would still execute the reader in both builds. Sharing a build output risks changing dependencies and error timing. No dead path or behavioral defect was found.

## S5 (disproved) Signal burst helper

The stub at tests/default.nix:48-59 ignores TERM and exits 37 or 0. Both drivers also accept 143, exclude 127 and verify cleanup. A successful child and a failing child exercise different outcomes of the launcher wait loop. The first comment omits the allowed 143.

Parameterization saves no executions. Retain both cases, cleanup checks, burst spacing and child lifetimes. Comment-only churn does not qualify.

## S6 (vetoed) Terminal observation windows

The first window checks silence after direct INT. The second catches delayed duplicates after the first INT. The /count-int stub signals readiness before either event and provides no processing acknowledgement. File existence alone cannot establish either negative assertion.

Keep both windows. They are observer delays, separate from the protected victim sleeps. Preserve sleep 60, both 0.06 second race lifetimes, the 0.05 second stub loop and bounded readiness polling. No deterministic replacement was verified.

## Additional performance and CI checks

Recomputed the geometric means and paired 95% lower bounds from all ten pairs per experiment in 10wh.md. Layer merge yielded 1.120815x and 0.924006x. Config extraction yielded 1.547893x and 1.319664x. Neither lower bound reaches 1.5x. The layer fixture also lacks permission and whiteout coverage.

The ci-wins.md waitpid guard only accelerates the early-exit failure. It saves no time on the passing 5.3.20 path and cannot replace either observation window. No separate speedup accepted. CI builds distinct example targets and both action tags match actions.lock. No workflow change needed.
