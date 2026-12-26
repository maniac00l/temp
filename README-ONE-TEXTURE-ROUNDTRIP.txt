VI REPACK - ONE TEXTURE ROUND-TRIP PILOT

PURPOSE
  Prove the actual TTPF writer path on one disposable texture before a Vodka
  runtime test. This uses OpenRage's GTA VI TTPF writer, not SixNG replacement
  syntax.

DEFAULT PILOT TEXTURE
  hash_202a989f70d6bc15
  Audit row 118: 2048x2048, BC7_UNORM_SRGB, zlib-only, one mip.
  SixNG export was complete, OpenRage/SixNG mip counts matched, and the row
  is not marked BCPack-coded. The OpenRage build script verifies the
  bc7-encode feature and the ttpf replace command.

RUN ROUND-TRIP ONLY
  pwsh -NoProfile -ExecutionPolicy Bypass -File "C:\VI\Repack\RUN-ONE-TEXTURE-ROUNDTRIP.ps1"

RUN AND INSTALL FOR VODKA TEST
  Close GTA VI and Vodka first, then:
  pwsh -NoProfile -ExecutionPolicy Bypass -File "C:\VI\Repack\RUN-ONE-TEXTURE-ROUNDTRIP.ps1" -InstallForVodka

OPTIONAL
  -TextureHash hash_0123456789abcdef
  -MaxWidth 854 -MaxHeight 480

WHAT IT DOES
  - Verifies the test copy and installed source pack have identical SHA256.
  - Creates a separate per-job source backup.
  - Exports the selected texture from the disposable TTPF using OpenRage.
  - Resizes the PNG with DirectXTex while preserving aspect ratio.
  - Calls OpenRage ttpf replace to write a new TTPF, preserving original
    texture format and mip count.
  - Reopens the candidate with OpenRage, checks dimensions/format/mips,
    exports the texture again, and runs ttpf plan.
  - Never writes over the test copy.
  - Does not install anything unless -InstallForVodka is supplied.

VODKA DEPLOYMENT / ROLLBACK
  With -InstallForVodka, the script first makes and verifies a backup under:
    C:\VI\Repack\backups\vodka-tests\<job-id>\
  It then installs the candidate into:
    <GameRoot>\data\ttdb\graphics\ttdb_graphics.ttpf
  A rollback script is written beside the backup:
    ROLLBACK-VODKA-TEST.ps1

IMPORTANT LIMITS
  - The current candidate audit's levels_material_users field is empty for
    this pack; its scope is levels.rpf only. This does not prove that the
    texture is globally unused or used by a ped/wardrobe.
  - OpenRage explicitly describes a resized TTPF as a structural result;
    no in-game load has been proven. The Vodka run is the first runtime test.
  - A successful OpenRage read-back is necessary, not proof of game acceptance.
  - If the game crashes or textures are corrupt, run the generated rollback
    script. Do not batch-convert additional textures until this one passes.

REQUIREMENTS
  - PowerShell 7
  - OpenRage CLI: tools\openrage\build-main\openrage-cli-main.exe
  - DirectXTex: downloads\directxtex\texconv.exe
  - A current candidate audit and matching ttdb_graphics.ttpf test copy
