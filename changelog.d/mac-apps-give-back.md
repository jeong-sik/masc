### Fixed

- Somebody who types a password in an app that a `front` run of `mac-apps` has brought up stays in that app when they go on to the next field. Before, the app that they had used earlier could come back to the front, and the rest of what they typed went there. (#PRNUM)
- On macOS 26, a window that somebody has just clicked stays on top when a `mac-apps` run presses something in another window of the same app right after that. (#PRNUM)

### Changed

- `mac-apps` gives somebody who uses the same app as a Keeper their window and keyboard back after a step has brought up another window. When a `front` run has filled in a password and nobody has used the Mac since, the app that was in front before comes back. (#66179)
