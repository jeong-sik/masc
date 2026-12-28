(** A person's emoji on a message this app's bot wrote, as a turn of the
    Keeper (RFC a-keeper-uses-slack-to-the-full §3.3). This module names the
    reaction, words it for the Keeper and reads what Slack's event leaves
    out; {!Server_slack_in_process_gateway} gates it and accepts it. No
    emoji has a meaning here: the Keeper gets its Slack name. *)

type t =
  { channel_id : string
  ; message_ts : string  (** The bot's message. *)
  ; user_id : string  (** Who reacted. *)
  ; emoji : string  (** Its Slack name, without colons. *)
  ; event_ts : string  (** When they reacted. *)
  }

val attention_key : t -> string
(** One per reaction: another person, another emoji, and the same emoji put
    on again after it was taken off each have their own. The event Slack
    sends again has the same. *)

val operation_id : t -> string
(** From {!attention_key}, hashed: an emoji name such as [+1] or
    [wave::skin-tone-2] has characters an operation id refuses. *)

val thread_root : message_ts:string -> Slack_rest_client.conversations_replies_ok -> string option
(** The thread to answer in: the message's thread, or the message itself
    when it has none. [None] when Slack gave no message. *)

val content : t -> string
(** What the Keeper reads: which emoji, on which of its messages. The message
    is not quoted. The turn's speaker is the person who reacted, so text put
    in their input would go on the session record as theirs (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.5). The Keeper
    reads the thread when it needs the text, and that read names each
    writer. *)

(** What is asked of Slack besides [users.info]. *)
type reads =
  { channel :
      channel_id:string -> (Slack_rest_client.conversation_info_ok, string) result
      (** Read at most once per reaction. The kind is required if the event
          omitted it. A channel label is optional even on a cache miss. *)
  ; message :
      channel_id:string ->
      ts:string ->
      (Slack_rest_client.conversations_replies_ok, string) result
  }
