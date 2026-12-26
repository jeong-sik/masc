(** What stands in for [ssh] and for the machine it reaches, for tests of a
    Keeper that works on an SSH endpoint.

    The stand-in gives the command line it was started with to a shell of this
    host, as an endpoint's login shell gets it, and that shell finds the test's
    shim under the name an endpoint runs it by. So a test writes only a shim: it
    answers [--probe], and otherwise reads one request. Saying that the machine
    is ready and holding the shared connection open are the command line's.

    The answer to [--probe] ends with a newline, as that of the shim does. A
    connection stays open after it, so the server waits for the line and not for
    the end of the output. *)

val install : ?on_dial:string -> dir:string -> shim:string -> unit -> string
(** Writes the stand-in to [dir ^ "/ssh"], so that [dir] can go on a [PATH]
    too, and returns that path. [shim] is the text of the shim's script.
    [on_dial] is shell text that runs first, with the arguments of [ssh] as its
    own: a test that has to see them, or to refuse a host, does it there. *)

val save_key : string -> unit
(** Puts a file where the server looks for a private key or for pinned host
    keys, unless one is there. The server reads both before every command. *)

val save_keys : base_path:string -> Exec_ssh_endpoint.t -> unit
(** {!save_key} for both files of an endpoint of this workspace. *)

val save_registered_keys : base_path:string -> unit
(** {!save_keys} for every endpoint the workspace's [runtime.toml] declares. *)

val as_server : sw:Eio.Switch.t -> (unit -> 'a) -> 'a
(** Runs a test with [sw] as the server's root switch, which the connections to
    endpoints belong to, and ends them after it. *)
