(** The queue reader of every arrived-row preview.

    {!Keeper_arrived_stimuli} opens no file: its caller passes the reader. The
    Agent Core post-tool round and the official-client tool result both pass
    this one, so a row one runtime withholds cannot be listed by the other. *)

val read :
  config:Workspace.config ->
  keeper_name:string ->
  unit ->
  (Keeper_event_queue_state.pending_selection list, string) result
(** The Keeper's pending rows allowed by {!Keeper_librarian_context_readership}.
    A superseded or unverified rejection cannot steer a running model.
    The metadata is read on every call, so a
    readership change during the run applies from the next round. Absent or
    unreadable metadata is [Error]: readership cannot be judged, and the caller
    lists nothing for that round. The queue is not changed. *)
