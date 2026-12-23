### Changed

- Kimi Code and Mistral Vibe can run a patch walk, an answer review and a fork.
  They were passed over because they save every session in the operator's
  folder. Such a run, and a completion review, now gets a home of its own that
  links to the operator's settings and sign-in, and the home goes with the
  client process. A Keeper's own turns keep the operator's folder. The turn
  ending `official_client_guest_sessions_in_server_home` is gone (#PENDING3).

### Fixed

- The usage of a Kimi Code sign-in is filed under the folder Kimi signs in
  from, `KIMI_CODE_HOME` or `~/.kimi-code`. It was filed under `~/.kimi`, a
  folder Kimi Code does not read (#PENDING3).
