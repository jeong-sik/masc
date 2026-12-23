(** The compaction anchor of one official-client run.

    A fresh provider session is started from a window of the history. What the
    window leaves out is archived as the Keeper's compaction anchor, and the
    anchor goes in front of the window. *)

type t

val start :
  client:string ->
  base_path:string ->
  keeper_name:string ->
  history_front:Keeper_turn_history.front ->
  t
(** The state of one run, over all its attempts. It holds the Keeper's latest
    anchor and commits none until {!supersede} or {!shrink} says that the
    provider refused an input. [client] names the client in the log. *)

val supersede :
  t ->
  runtime_id:string ->
  Keeper_official_client_session_store.superseded_input_rejection ->
  bool
(** Take over from the input rejection the last session ended with. The answer
    is whether this start carries the anchor and no history; once true, it stays
    true for the run. *)

val shrink :
  t ->
  unbounded_capacity_bytes:int ->
  previous_capacity_bytes:int ->
  capacity_bytes:int ->
  unit
(** The provider refused the size, and the next attempt has [capacity_bytes].
    From here on, what an attempt leaves out is committed. *)

val attach :
  t ->
  anchor_only:bool ->
  offered:Agent_core.Types.message list ->
  windowed:Agent_core.Types.message list ->
  Agent_core.Types.message list
(** [windowed] with the anchor in front, when it leaves out something of
    [offered] or [anchor_only]. A window that already holds the Librarian's
    working state or an anchor is returned as it is. *)

val pinned_messages : Agent_core.Types.message list -> Agent_core.Types.message list
(** The messages that belong to no atom of the history: what an [anchor_only]
    start carries. *)

val latest :
  client:string ->
  base_path:string ->
  keeper_name:string ->
  Keeper_compaction.compaction_anchor option
(** The Keeper's latest anchor. One that cannot be read is logged and [None]. *)
