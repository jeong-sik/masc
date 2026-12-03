### Fixed

- Runtime → Add-ons → 패키지 탐색 lists the installed packages under the workspace packages folder, one line per package carrying its id and revision, with refused manifests grouped after them. The route no longer accepts a `directory`, so a member holding a read token no longer enumerates workspace folder names through it, and hidden workspace folders no longer appear in the catalog (#PRNUM).
