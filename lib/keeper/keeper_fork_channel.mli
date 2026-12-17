(** Verify the native envelope against the ordinary chat contract both
    before admission and after journal replay. *)
val make :
  keeper:string -> address:Keeper_fork_dialogue.address -> uid:Keeper_id.Uid.t ->
  source:Yojson.Safe.t -> message:string -> (Keeper_fork_dialogue.t, string) result

val validate :
  keeper:string -> message:string -> Keeper_fork_dialogue.t ->
  (Keeper_chat_operation_payload.decoded_source, string) result

val input : message:string -> Yojson.Safe.t
(** The operation input of a text message without files. The admission
    digest covers it, so a handed back message is the original one. *)

val slack_conversation_id : channel_id:string -> string
