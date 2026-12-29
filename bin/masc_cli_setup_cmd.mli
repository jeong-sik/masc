(** [masc setup] and the steps its screens ask one at a time.
    [--workspace-pool] manages a dedicated Linux worker independently. *)

val cmd : int Cmdliner.Cmd.t
(** [masc setup]: the screens on a terminal, or every step in one run
    ({!Masc_cli_setup.run_with_selection}) with a [--sandbox-profile], with
    [--no-browser] or [--models-later], or away from a terminal. *)

val preflight_cmd : int Cmdliner.Cmd.t
val server_cmd : int Cmdliner.Cmd.t
val stop_owner_cmd : int Cmdliner.Cmd.t
