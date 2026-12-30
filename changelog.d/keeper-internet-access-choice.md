### Changed

- The dashboard calls a Keeper's `network_mode` 「인터넷 접근」 everywhere, with the choices 「막음」, 「제한 없음」 and 「허용한 주소만」. The settings, the create window and the Sandboxes screen used three different names for one choice.

### Fixed

- A new Docker Keeper can be given internet access in the create window. The choice was there only for microVM, so a Docker Keeper always started blocked.
