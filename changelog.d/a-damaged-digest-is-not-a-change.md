### Fixed

- A save of a wiki page whose `expected_sha256` is not a SHA-256 (cut short, mistyped or in capitals) is refused as an invalid field. Before, the answer said that the page had changed since it was read, and a program that read it again found no change.
- The same holds for a patch: `expectedRevision` of `savePatch` and `deletePatch`, and `expected_revision` of `masc_my_patch_save` and `masc_my_patch_delete`.
- A damaged digest in the log of recorded model runs no longer makes the server delete the recorded input or output of that run when it starts. The damaged row is refused, and no file is deleted while a row cannot be read.
