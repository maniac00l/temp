# Qwen handoff — full VI Repack environment review and first safe texture reduction

## Objective
Take the existing `C:\VI\Repack` environment from census/audit into one controlled, reversible, real TTPF texture reduction test for the GTX 1050 Ti 4 GB / Vodka 0.92-a workflow.

## Input
The user will run the root-level `COLLECT-REPACK-REVIEW.ps1` and upload the resulting `_INBOX\REPACK-REVIEW-<timestamp>.zip`. It contains the local scripts (including `RUN-ONE-TEST.ps1`, `RUN-AUTO-ONE-TEST.ps1`), README files, small JSON/CSV/log reports, SixNG/DirectXTex/Forge9 help, tool hashes, and machine diagnostics. It deliberately excludes game archives, original TTPF/RPF files, DDS/PNG exports and large caches.

## Known environment facts
- Windows 10, PowerShell 7, i7-4770, GTX 1050 Ti 4 GB, 16 GB DDR3-2400.
- Workspace: `C:\VI\Repack`.
- SixNG installed at `tools\SixNG\sixng.exe`, version 0.55.1.
- DirectXTex tools present under `downloads\directxtex\`: `texconv.exe`, `texdiag.exe`, `texassemble.exe`.
- Forge9 under `downloads\forge9\`.
- OpenRage 0.2.0 source/build is present.
- Baseline graphics audit succeeded on `ttdb_graphics.ttpf`: 912 inventory rows, 66 candidates selected by width >854 OR height >480; 66 DDS exports were produced. Original pack SHA256 and backup were verified by the census.
- Existing audit report is under `reports\candidate-audit\ttdb_graphics_candidate_audit_20261224_170730\`.
- Census evidence is under `reports\texture-census\ttdb_graphics_20261224_140026\`.
- User's intended output profile is about 854x480 (480p), preserve aspect ratio, keep original mip chain where valid.
- User wants one requested test texture placed in `C:\VI\Repack\test`, then a finished launcher to audit, resize/re-encode, rebuild the TTPF, verify it, back up originals and allow a safe Vodka test.
- Do not touch the installed game or original TTPF during the first experiment.

## External tool findings to respect
- SixNG `--bake-res 2k` is NOT a downscaler for raw game textures. It raises resolution for procedural/composited bakes and explicitly leaves raw unbaked textures and lossless DDS untouched.
- DirectXTex `texconv` is available locally and can resize/re-encode DDS, but it does not by itself rebuild a valid RDS5/TTPF store.
- Ahmet-Dedeler/bcpack-rs is a more complete independent BCPack decoder/exporter (BC1/3/4/5/6H/7, DDS arrays/cubemaps), but it is not a TTPF writer or texture downscaler. The local workspace contains OpenRage BCPack code; determine exact overlap from actual source/tool hashes rather than assuming bcpack-rs is already installed.
- Do not infer that a successful DDS export proves the texture can be re-encoded and inserted into TTPF. BCPack tables/encoder support, BC7/BC6H fidelity, array/slice layouts, mip-tail layout and RDS5 table rewriting are separate gates.

## Required review
1. Read every collected PowerShell/CMD script and README, especially `RUN-ONE-TEST.ps1` and `RUN-AUTO-ONE-TEST.ps1`. Identify conflicting, stale, duplicated or unsafe scripts. Keep known-working audit baseline intact.
2. Read all collected candidate audit JSON/CSV and census reports. Identify the best first candidate based on actual export completeness, dimensions, format, mip chain, BCPack coder presence, BC7/BC6H constraints, and levels.rpf material-use evidence. Zero users in levels.rpf means only not found in levels.rpf.
3. Verify the exact CLI syntax from captured local help. Never invent SixNG/Forge9/OpenRage/DirectXTex flags or JSON fields.
4. Check whether OpenRage 0.2.0 currently has a usable writer path for replacing one texture in a copied RDS5/TTPF while preserving all other data. Locate the exact API/CLI path and tests. If not proven, state the missing writer capability plainly.
5. Design one disposable-copy experiment for exactly one texture:
   - source and backup SHA256 before;
   - extract native source DDS;
   - validate dimensions/format/mips and arrays/slices;
   - resize to max 854x480 preserving aspect ratio (never upscale);
   - preserve correct semantic format (colour, normal, mask/HDR) and mip semantics;
   - re-encode to supported BCn/BCPack representation;
   - rebuild only the disposable TTPF copy;
   - re-open/re-extract the changed texture and compare all untouched texture hashes/payloads;
   - verify the rebuilt TTPF tables and SixNG can parse it;
   - keep rollback and original pack byte-identical.
6. If and only if writer + round-trip path is proven, produce a complete ready-to-run `.ps1` + `.cmd` + README for one-texture test. Keep it under a new versioned folder; do not replace the baseline until it succeeds.
7. If writer support is not proven, produce the smallest targeted probe to establish it, not a pseudo-repacker.
8. Recommend the next test to validate in Vodka 0.92-a and what metrics/logs to capture: dedicated VRAM, shared GPU memory, system commit, page faults, texture pop-in/stutter, average FPS and frame-time percentiles. No FPS gain claims without A/B measurements.

## Deliverables
- Findings first; concise, concrete, exact file paths and line references.
- Script safety table: keep / revise / supersede / quarantine.
- Ranked first texture test with evidence.
- Exact writer/repack status and any blockers.
- Ready-to-run files only if actually safe; otherwise one precise probe.
- Preserve the repository's current folder conventions and move superseded files into `backups\superseded`.
