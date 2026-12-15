val run : base_path:string -> port:int -> int
(** Asks this workspace's running server to stop and waits until the process
    that was asked no longer holds the workspace. The kernel says which
    process holds the lease and announces loopback [port]
    ({!Server_upgrade_preparation.owner_without_making}); only that process is
    sent one SIGTERM, with host-UID kernel lease + port announcement authority
    ({!Server_upgrade_preparation.stop_account_server}). Nothing is forced
    down, and no credential is read or sent. A lease owner that announces
    another port, or none, is named and left running. Once the request is
    sent, the kernel is asked again until that process lets go of the lease
    or the lease can no longer be checked. There is no deadline. Ctrl-C
    ends the watch while the shutdown continues. Nothing
    is made in a workspace whose lease was never taken.
    Returns 0 when no process holds the lease at the end, because the server
    exited or none ran. Returns 1 when a process still holds it (the one that
    was not asked, or another that took the workspace as the server left) or
    the lease could not be read. *)
