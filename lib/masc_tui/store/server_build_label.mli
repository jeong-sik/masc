(** The build of this TUI and of the server it talks to, and whether they differ. *)

val tui_build_label : Model.t -> string
(** Concise TUI executable build label derived from [m.tui_version] and the
    first 8 chars of [m.tui_commit] (e.g. ["v0.81.0 (2a58dc57)"], ["v0.81.0"]
    when commit is absent/blank, or [""] when both are absent). Safe on short
    commit strings. *)

val server_build_label : Model.t -> string option
(** Concise connected server build label derived from
    [m.server_identity.observer_version] and [observer_commit] (falling back to
    [server_identity.health] before the observer handshake completes), e.g.
    [Some "v0.81.0 (4a271ac5)"], or [None] when neither version nor commit has
    been observed. *)

val build_commit_mismatch : Model.t -> bool
(** [true] iff both the TUI's embedded commit and the server's reported commit
    are non-empty and disagree. *)
