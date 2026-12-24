VI REPACK - GRAPHICS CANDIDATE AUDIT

FILES
  RUN-GRAPHICS-CANDIDATE-AUDIT.ps1   Main PowerShell 7 audit
  RUN-GRAPHICS-CANDIDATE-AUDIT.cmd   Double-click launcher

INSTALL
  Extract both files into:
    C:\VI\Repack\

RUN
  Double-click RUN-GRAPHICS-CANDIDATE-AUDIT.cmd

WHAT IT DOES
  - Finds the latest ttdb_graphics one-pack census.
  - Verifies the copied test pack, its backup, and the original game store all
    still have the same SHA256.
  - Selects textures larger than 854x480 from the OpenRage inventory.
  - Uses SixNG to export only those hashes as native DDS files. The returned
    metadata includes SixNG's mip count recovered from the store layout.
  - Indexes levels.rpf if needed and builds SixNG material-to-texture usage data.
  - Queries material/model use for each candidate hash.
  - Writes graphics-candidate-audit.json and graphics-candidates.csv under:
    C:\VI\Repack\reports\candidate-audit\<job-id>\

GITHUB HANDOFF
  Commit only:
    graphics-candidate-audit.json
    graphics-candidates.csv

  The DDS files and per-hash raw logs can remain local. The DDS files are source
  evidence, not converted game assets.

SAFETY
  This is a read-only audit. It does not resize textures, rewrite a TTPF, or
  modify/install anything in the game directory. It writes only under
  C:\VI\Repack\.

REQUIREMENTS
  - PowerShell 7 (pwsh.exe)
  - SixNG at C:\VI\Repack\tools\SixNG\sixng.exe
  - The completed ttdb_graphics census and original test/backup files
