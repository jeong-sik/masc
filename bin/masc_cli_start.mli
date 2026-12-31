(** Starting the server: [masc start], the bare [masc], and the diagnostic
    [masc schema-observe]. *)

val cmd : int Cmdliner.Cmd.t
(** [masc start]. *)

val front_door : int Cmdliner.Term.t
(** [masc] with no subcommand: the fleet TUI on a terminal, the server
    everywhere else ({!Masc_front_door.decide}). On a terminal without
    [masc-tui] it starts the server only for a workspace the operator named or
    recorded. A [--host] other than the default, or a server option such as
    [--record-default], starts the server at once. *)

val schema_observe_cmd : int Cmdliner.Cmd.t
(** [masc schema-observe]: a server on a workspace of its own that writes what
    schema work it did ({!Masc_schema_observation_report}). *)
