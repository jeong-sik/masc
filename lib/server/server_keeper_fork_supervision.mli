val reconciler :
  sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> config:Workspace.config -> unit -> unit
(** One pass of the returned function pulses the fork runner of the workspace.
    Without one, it starts the fork service if forks are on disk, whose
    Keepers may have stopped forking, or if a Keeper of the workspace can fork.
    A start that fails is logged and tried again by the next pass. *)
