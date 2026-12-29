### Changed

- A Keeper that gets the answer it was waiting for, or that finds a tool call an interrupted turn left open, no longer encodes its whole history again to save it: only the messages it adds are encoded, and a turn that read the end of its history no longer reads the rest to close that call. Going on after a pause, a retry or an approval compares the stored history with the point it stopped at without reading that point's messages again. The stored history is the same.
