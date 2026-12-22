(** [masc runtime-client-path]: where an official client runs from, as the
    runtime will spawn it ({!Runtime_official_cli_install.locate}). The
    setup wizard asks this instead of looking for the client itself, so its
    list, its selection and the runtime's verification agree (masc #37747).
    Prints one JSON object on stdout and returns the exit code. *)

val client_name : Runtime_official_cli_install.client -> string
(** The name a command takes the client by. *)

val client_arg : Runtime_official_cli_install.client Cmdliner.Arg.conv
(** {!client_name} of every official client. *)

val to_json
  :  client:Runtime_official_cli_install.client
  -> command:string
  -> path:string option
  -> Yojson.Safe.t
(** In [masc.runtime_client_path.v1] the resolved [path] is [null] when the
    client is absent. [login_args] excludes the executable. An empty list
    means sign-in runs the executable on its own. *)

val run : client:Runtime_official_cli_install.client -> command:string option -> int
(** [command] defaults to the client's own name. *)
