### Fixed

- Direct Discord personal-memory recall now verifies the original ingress receipt via full-history prefix-cached `Keeper_external_attention.confirm_original` instead of the 64 KB tail scan, preventing silent recall drops past 64 KB and propagating incomplete-tail or decode errors instead of returning `Ok None`. Removed the unused 64 KB `Keeper_external_attention.record` and `recent_recorded_item` paths.
- Interactive login device-code extraction now uses a bounded non-empty line window anchored to device-verification URLs and prompts, clearing immediately after a device code is captured or after 5 unrelated non-empty lines so generic banners, docs URLs, and subsequent `HTTP-4000`/`EXIT-CODE`/`UTF8-JSON` diagnostics are no longer emitted as spurious device codes.
