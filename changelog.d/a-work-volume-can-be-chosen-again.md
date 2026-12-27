### Added

- The operator tool `masc_sandbox_volume_choose_again` asks again which work volume an Apple container Keeper uses: stay, copy the older volume other workspaces may share, change to another volume of this Keeper that is still there, or start empty. The Keeper goes on with its present volume until the answer, which applies the next time its sandbox starts. When a copy fails or the server stops during it, the Keeper goes on with its present volume and the operator is asked again. No volume a Keeper worked on is deleted and no files are merged.
