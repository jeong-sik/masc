(** [masc share show]: what the [share] table of runtime.toml would show
    (RFC accounts-read-a-running-installation 3.7).

    The command asks the server that holds the workspace. The server counts the
    Board, lists the wiki and reads the artifact metadata, and it reads the
    table from the file as it is now, so the answer holds before the server is
    restarted to use a new table. The command prints {!Share_preview.render}. *)

val run : base_path:string -> port:int -> agent:string -> int
(** Asks the process that holds the lease of [base_path] and announces [port]
    as the server of a single user ({!Masc_cli_runtime_config_remote.find_to_ask}).
    That needs the sign-in [masc login] keeps for [agent].

    The result is the process exit code: [0] when every chosen name leads to
    something and the table reads, [1] when a hearth shows nothing, a wiki page
    or an artifact is missing or unreadable, the table does not read, or the
    server could not be asked. The reason of the last is on stderr. *)
