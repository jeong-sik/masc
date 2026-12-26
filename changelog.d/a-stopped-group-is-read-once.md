### Performance

- When a stopped command's whole process group has exited, masc reads the group's members once and reaps it. On macOS it used to send a last SIGKILL to the empty group and read the members a second time.
