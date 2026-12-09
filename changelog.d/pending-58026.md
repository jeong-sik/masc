### Changed

- Patchbay no longer saves a patch that declares `[[inserts]]`. Nothing runs those hooks until RFC-a-patch-cable Stage 3, so a saved hook looked like a guard that never applied. An operator's `savePatch` answers `PatchValidationFailure` and names `[[inserts]]`; a Keeper is refused earlier for authority. Remove the inserts to save. Patch files already on disk that declare inserts still load, show their hooks, and keep their cables working. In the rack the hook menu is off, a patch with hooks cannot be saved until 「훅 제거」 removes them, and hooks say they do not run yet (#PR).
