### Performance

- Recording a tool call, a Keeper metric or a captured request no longer asks the file system about the day's file on the server's main domain. The size check, the rotation of a full file and the write now run as one job on a system thread, and so does the clean-up of a store that keeps a byte budget, which lists the store and reads the size of every file after each row.
