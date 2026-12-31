(** [masc setup] and the steps its screens ask one at a time.
    [--workspace-pool] manages a dedicated Linux worker independently. *)

val cmd : int Cmdliner.Cmd.t
(** [masc setup]: the screens on a terminal, or every step in one run
    ({!Masc_cli_setup.run_with_selection}) with a [--sandbox-profile], with
    [--no-browser] or [--models-later], or away from a terminal. Without the
    screens, a run that asks a model needs a workspace that the operator named
    ({!Masc_cli_workspace.workspace_choice}) and makes nothing otherwise. *)

val preflight_cmd : int Cmdliner.Cmd.t
val server_cmd : int Cmdliner.Cmd.t
val stop_owner_cmd : int Cmdliner.Cmd.t
