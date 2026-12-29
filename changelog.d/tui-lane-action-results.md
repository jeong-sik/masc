### Fixed

- The Add-on menu and `/addon act` now use the same receipt. Repeating an unresolved action on the same worker checks the original request. Only the matching reply can close its editor. Use `/addon forget <worker> <request> --allow-duplicate` to stop tracking an uncertain request locally after checking the risk of repeating it.
