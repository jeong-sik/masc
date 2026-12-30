### Added

- `scripts/review/wake-trace.py` can compare selected GitHub delivery attempts with the receiving webhook, Patchbay and Keeper records. It groups retries by GUID and leaves a missing local receipt explicit. If an attempt cannot be read, the command keeps the verified results, lists the unavailable IDs and exits with status 3. The command stays read-only.
