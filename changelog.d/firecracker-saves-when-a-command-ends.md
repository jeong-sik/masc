### Changed

- A Firecracker VM saves files to its work disk once, when a command ends, and
  reports the end only after that. It used to wait for the disk at every single
  write, so unpacking a large tool took minutes. A finished command's files are
  kept as before, even when the VM is stopped right after it. If the VM dies
  while a command is running, that command can lose more of what it had written
  than before. A command whose files cannot be saved fails and says why. MASC
  also has the VM save its files before it stops the VM.
