(** Terminal delivery from the canonical committed reply. The loader must
    select one persisted assistant row by exact turn and destination, never by
    text or timestamps. Provider events cannot authorize a send.
    [begin_answer] is called with the settled turn right before [send] takes
    what the run leaves, not for a notice of a failure; an [Error] sends
    nothing. *)
val deliver : events:Keeper_chat_events.t ->
  load_blocks:(Ids.Turn_ref.t -> (Keeper_chat_blocks.chat_block list option,string) result) ->
  begin_answer:(Ids.Turn_ref.t -> (unit,string) result) ->
  send:(string list -> (unit,string) result) -> (unit,string) result
