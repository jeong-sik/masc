val earlier :
  base_path:string -> keeper:string -> trace_id:Keeper_id.Trace_id.t ->
  Keeper_fork_dialogue.address -> (Yojson.Safe.t list, string) result
(** What people and the Keeper said earlier in the room of this address, one
    Slack thread or one Discord channel, oldest first. Rows come from the
    Keeper's recent transcript and carry its redaction. Other rooms, tool
    rows, reactions and failed or unconfirmed answers are left out. The
    message being answered is not in the transcript yet.

    Only rows of the conversation running in [trace_id] are given
    ({!Keeper_session_record.holds_row}), and none while the session record
    does not read. *)

module For_testing : sig
  val in_room : Keeper_fork_dialogue.address -> Keeper_chat_store.chat_message -> bool
end
