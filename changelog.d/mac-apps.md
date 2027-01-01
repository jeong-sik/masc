### Fixed

- The `mac-apps` worker exits when masc is killed during `mac_run`, so a leftover worker no longer prevents the restarted server from capturing app windows. (#65782)
