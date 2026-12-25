# Qwen review request — GTA VI texture candidate audit / next safe test

You are reviewing an existing, successful local workflow. Do not replace working files merely to modernize them.

## Project state
- Workspace: `C:\VI\Repack\`
- Active audit: `C:\VI\Repack\RUN-GRAPHICS-CANDIDATE-AUDIT.ps1`
- Active audit completed successfully on 2026-12-24. Its report is under `reports\candidate-audit\ttdb_graphics_candidate_audit_20261224_170730\`.
- The audit exported native DDS files to `exports\audit\SixNG\ttdb_graphics_candidate_audit_20261224_170730\`.
- Audit JSON and CSV are the authoritative candidate index. Census evidence is under `reports\texture-census\ttdb_graphics_20261224_140026\`.
- A Qwen-proposed revision is at `01_QWEN\untested\suggestions\RUN-GRAPHICS-CANDIDATE-AUDIT.ps1`. It is untested and must not replace the active script without review.
- Existing next-stage workflow files are `RUN-ONE-TEST.ps1`, `RUN-ONE-TEST.cmd`, and `README-RUN-ONE-TEST.txt` in the workspace root. Inspect these before proposing another pipeline.
- Hardware target: legacy GTX 1050 Ti 4 GB. Goal is measured reduction of texture memory pressure / stutter, not theoretical payload savings presented as FPS gains.

## Known candidate-revision defects to verify and fix
1. It builds the source store path with `$StoreId.Replace('/', '')`. This removes the path separator. The working active script uses `Replace('/', '\\')`.
2. Its mip regex is `(?<mips>\d+)\s+mip(s)`, which does not match the literal OpenRage output `8 mip(s)`. The actual inventory has 912 rows and uses DXGI values in parentheses, e.g. `Bc7Unorm (0x313)`.
3. It has no explicit array/slice/cubemap classification gate. Do not silently call every candidate a 2D texture.
4. Verify its greedy body capture against the complete inventory, including body descriptions with commas and BC coder annotations.
5. Verify all report fields and process exit codes against the successful audit output. Preserve the active script's proven behavior.

## Required work
1. Read the active audit script, Qwen candidate, complete audit JSON/CSV, SixNG command outputs, census summary, OpenRage inventory, and current `RUN-ONE-TEST.ps1` plus its README.
2. Determine whether the Qwen candidate has useful improvements. Return a defect list with exact line references and a corrected candidate only if it adds measurable value. Keep it under `01_QWEN\untested\suggestions\` until it has been run successfully.
3. Analyze the actual 66-candidate audit output and rank the next test candidates by:
   - export completeness and decode confidence;
   - format and dimensions;
   - whether the texture appears in `levels.rpf` material-use data;
   - whether it is likely a meaningful memory target;
   - array/slice and BC coder constraints.
   A zero result from `texture-users levels` means only “not found in levels.rpf”, not globally unused.
4. Inspect `RUN-ONE-TEST.ps1` and determine whether it safely implements the next stage. Prefer one disposable-copy experiment, one texture, strict before/after verification, and rollback. Do not touch the game install or original TTPF.
5. Propose the single next action that advances the project fastest while retaining a reproducible baseline. If the current one-test script is already correct, say so and specify only the required input/selection.
6. Do not invent benchmark results, FPS gains, material roles, texture semantics, or SixNG output fields. Clearly separate observed data from hypotheses.

## Deliverables
- Concise findings first.
- A prioritized next-test shortlist with hashes, dimensions, format, mip data, export validation, and actual material-use evidence.
- A corrected Qwen candidate script only if warranted.
- A minimal test plan and exact files/paths to retain.
- No generic tutorials, repeated user questions, or unnecessary reformatting.
