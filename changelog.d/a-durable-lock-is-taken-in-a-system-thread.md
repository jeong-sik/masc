### Performance

- Taking a durable file lock no longer makes its five file-system calls on the server's main domain. Resolving the lock's path is one job on a system thread, and opening the file, trying the lock and checking the file is another. A session, setting or checkpoint store that is about to write waits for them as a fiber.
