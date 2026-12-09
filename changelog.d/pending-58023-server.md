### Fixed

- Patchbay `savePatch` and `deletePatch` answer a server disk failure (the patches directory, its lock, or a patch file cannot be read, written, created or removed) with the new `PatchStorageFailure` member of `SavePatchResult` and `DeletePatchResult`. Before, it came back as `PatchValidationFailure`, so the editor told the writer their patch was wrong (#PR).
- A writer who is not the operator no longer sees the server's absolute config or workspace path in a save or delete refusal; host paths read as `<config_root>` and `<workspace>`, as in the quarantined-file list (#PR).
