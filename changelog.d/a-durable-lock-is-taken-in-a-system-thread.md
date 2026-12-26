### Performance

- Taking a file lock no longer makes its file-system calls on the server's main domain. Resolving the lock's path is one job on a system thread, and opening the file, trying the lock and checking the file is another. The stores for tasks, schedules, messages, settings and client sessions wait for them as fibers.
