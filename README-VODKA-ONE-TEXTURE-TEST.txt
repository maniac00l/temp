VI REPACK - ONE-TEXTURE VODKA PILOT
=====================================

The root RUN-AUTO-ONE-TEST.ps1 now uses OpenRage's native TTPF export/replace
commands. It does not use SixNG as a writer.

DEFAULT ACTION: BUILD ONLY
--------------------------
Open PowerShell 7 and run:

  pwsh -NoProfile -ExecutionPolicy Bypass -File "C:\VI\Repack\RUN-AUTO-ONE-TEST.ps1"

This:
  - Verifies the live game store and census copy still match the recorded SHA256.
  - Selects one validated, single-slice, single-mip, zlib BC4 candidate.
  - Exports that one texture with OpenRage.
  - Resizes it with DirectXTex, preserving aspect ratio and the 854x480 maximum profile.
  - Rebuilds a separate TTPF with OpenRage, preserving BC4 and one mip.
  - Reopens the rebuilt TTPF and checks texture count, target dimensions, format and mip count.
  - Writes the candidate under candidates\unvalidated and a JSON manifest.
  - Does NOT change the game installation.

CURRENT PILOT
-------------
The current audit selects:
  Index:       297
  Texture:     hash_5079016acda36979
  Original:    2048x2048 BC4, one mip, one slice
  Target:      480x480 BC4, one mip

The levels.rpf material scan found no match. This is not proof that the texture
is unused in other archives. The pilot is intentionally limited to one texture.

DEPLOY TO TEST WITH VODKA
-------------------------
Close GTA VI and Vodka completely, then run:

  pwsh -NoProfile -ExecutionPolicy Bypass -File "C:\VI\Repack\RUN-AUTO-ONE-TEST.ps1" -Action Deploy -ConfirmDeploy

The script:
  - Refuses deployment unless -ConfirmDeploy is present.
  - Verifies the live source hash and candidate hash.
  - Makes a timestamped backup under backups\game-files.
  - Installs the candidate using a temporary file and verifies the deployed hash.

Then launch Vodka 0.92-a normally and test. Do not treat a successful pack rebuild
as proof that the game supports the changed TTPF layout.

ROLL BACK
---------
To restore the exact original store:

  pwsh -NoProfile -ExecutionPolicy Bypass -File "C:\VI\Repack\RUN-AUTO-ONE-TEST.ps1" -Action Rollback

Rollback refuses to overwrite the game store if its current hash is not the
candidate hash recorded at deployment. It verifies the backup hash before restore.

IMPORTANT
---------
- Do not run Deploy while the game or Vodka is open.
- Keep the original backup and candidate manifest.
- A runtime test should record: game reaches menu, world loads, visual corruption,
  crashes, VRAM use, average FPS and frame-time/stutter behaviour.
- Texture-payload estimates are not measured VRAM savings.
