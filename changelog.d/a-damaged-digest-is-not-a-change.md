### Changed

- A save of a wiki page takes `expected_sha256` in lowercase, as the server gives it. Capitals were taken before and are refused now.

### Fixed

- A program that changes something sends back the SHA-256 of the version it read. Text that is not 64 lowercase hex characters was answered like another version ("it changed, read it again"), and reading again showed no change. Such a request is now refused, and the answer names the wrong field. This holds for wiki pages, patches, the model settings, accounts and their keys, the voice settings, the token sample request, `skills/get` over MCP, an Add-on's webhooks (its key, a test delivery and the registration at GitHub or Linear), the subscriptions to an Add-on, an attach from a preview, the grants on a shared folder and its removal, the retry of a waiting preparation, the documents chosen in a settings import, and the two revisions that `masc skills-refresh --apply` takes.
- When the server starts, it removes the stored files of an interrupted model run that no row of `exact-lane-runs-v7.jsonl` names. One damaged digit in the row of such a run made its real input look like such a file. The start now leaves the files of a run alone when a file its row names is not there, and writes a warning.
