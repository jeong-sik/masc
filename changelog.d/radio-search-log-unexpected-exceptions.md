### Fixed

- Radio sibling track resolution now logs unexpected exceptions with `LOG.warning` (including traceback) across all fallback lookup blocks and `asyncio.gather(..., return_exceptions=True)` branches, and propagates `asyncio.CancelledError` / non-`Exception` `BaseException` instead of silently swallowing them.
