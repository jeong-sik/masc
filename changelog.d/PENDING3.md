### Changed

- Kimi Code and Mistral Vibe can run a patch walk, an answer review and a fork.
  They were passed over because they save every session in the operator's
  folder. Now only a Keeper's own turn saves there. Every other run, Fusion and
  the check of an account included, gets a home of its own that links to the
  operator's settings and sign-in and goes with the client process. The turn
  ending `official_client_guest_sessions_in_server_home` is gone (#PENDING3).
- The client process of a completion review ends with the review (#PENDING3).

### Fixed

- The usage of a Kimi Code sign-in is filed under the folder Kimi signs in
  from, `KIMI_CODE_HOME` or `~/.kimi-code`. It was filed under `~/.kimi`, a
  folder Kimi Code does not read. Usage recorded under the old folder no longer
  joins the account's chart (#PENDING3).
