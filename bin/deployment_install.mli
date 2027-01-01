(** Local installation operations that share the server's Dashboard,
    source and shim decoders, or operate on exact paths and descriptors. *)
val commands : unit Cmdliner.Cmd.t list
