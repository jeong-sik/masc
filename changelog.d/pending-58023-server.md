### Fixed

- Patchbay `savePatch` and `deletePatch` answer a server disk failure (the configuration or patches directory, its lock, or a patch file cannot be read, created, written or removed) with the new `PatchStorageFailure` member of `SavePatchResult` and `DeletePatchResult`. Before, it came back as `PatchValidationFailure`, so the editor told the writer their patch was wrong (#PR).
- A writer who is not the operator reads a disk failure as the step that failed and the patch id, with no host path in any form. The operator reads the system error, and the server logs it once as a warning. Before, the reason carried the server's absolute config path to every writer (#PR).
- A Keeper whose `savePatch` or `deletePatch` is refused because the stored patch does not parse reads only the patch id. Before, the reason quoted the parse error, which repeats values from the file such as a cover path (#PR).
