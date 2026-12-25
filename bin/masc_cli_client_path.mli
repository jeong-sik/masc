(** [masc runtime-client-path]: where an official client runs from, as the
    runtime will spawn it ({!Runtime_official_cli_install.locate}). Setup asks
    this for the program it signs in with, so the login is the one the runtime
    then finds (masc #37747). Prints one JSON object on stdout and returns the
    exit code. *)

val client_name : Runtime_official_cli_install.client -> string
(** The name a command takes the client by. *)

val client_of_name : string -> Runtime_official_cli_install.client option

val cmd : int Cmdliner.Cmd.t
