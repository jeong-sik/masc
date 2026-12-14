(** What the server-bound Keeper may be shown of its working context now.

    A working context keeps queue events as sources, and a Board event may be
    shown only while the Keeper still reads its parent post. The Librarian
    capture and the Keeper recall both put stored context in front of a model,
    so both ask here and one rule decides for both. *)

type reader
(** One Keeper for the length of one read. Its effective meta is read at most
    once, the first time a Board source asks for it. *)

val reader : base_path:string -> keeper_name:string -> reader

val with_meta :
  config:Workspace.config -> keeper_name:string -> Keeper_meta_contract.keeper_meta -> reader
(** For a caller that has just resolved effective metadata. Keep the caller's
    Workspace backend. Each reader takes one authoritative backlog snapshot
    on its first rejection and must be discarded after this read. *)

type withheld =
  | Board_source_unreadable
  | Event_source_undecodable
  | Invalid_event_time
  | Invalid_verdict
  | Superseded_rejection
  | Rejection_authority_unavailable

val check : reader -> Keeper_event_queue.stimulus -> (unit, withheld) result
(** Model inputs require finite arrival and scheduled wake times, even
    when the queue keeps legacy rows. Board sources require effective
    readership. Verdicts require valid
    inputs, and a rejection also needs the current Task relation.
    [Rejection_authority_unavailable] is a failed read, so capture must
    not retire derived context from the incomplete observation. *)

val can_project : reader -> Keeper_event_queue.stimulus -> bool
(** True only when [check] succeeds. *)

val shown :
  reader ->
  Keeper_librarian_context.snapshot ->
  Keeper_librarian_context.snapshot * withheld list
(** The snapshot without the event sources that may not be shown and without
    every pocket that names one of them. A pocket is one merged text and can
    hold any prior source, so a partially retracted pocket is withheld
    until rewritten. Independently readable sources remain available. The stored
    snapshot is not changed. The list has one entry for each withheld source,
    in stored order. *)
