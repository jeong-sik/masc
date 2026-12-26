### Fixed

- Terminal UI: the section tree in Settings moves only when the selection passes the last row on the screen. It used to move three rows early.
- Terminal UI: after the window gets lower, the first key no longer moves the incident list or the Settings tree by a row.
- Terminal UI: the incident filter finds `client_http` and `sse_stream`, the words the raw JSON uses for a source.
- Terminal UI: a setting with two or three choices shows them side by side, as a Keeper's own settings do, and a value of several lines is edited on up to four rows.
- Terminal UI: when a value is longer than its row, editing in the middle of it also shows the text after the cursor.
