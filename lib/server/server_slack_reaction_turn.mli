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

(** Where the message is and what it says. *)
type place =
  { root_ts : string  (** The thread to answer in. The message itself when it has none. *)
  ; text : string option  (** Slack wire text. [None] when blank or not given. *)
  }

val place : message_ts:string -> Slack_rest_client.conversations_replies_ok -> place option
(** [None] when Slack gave no message. *)

val content : t -> message_text:string option -> string
(** What the Keeper reads. [message_text] is rendered already; only its
    start is quoted. *)

(** What is asked of Slack besides [users.info]. *)
type reads =
  { channel :
      channel_id:string -> (Slack_rest_client.conversation_info_ok, string) result
      (** Asked only when the event does not say what kind of conversation
          it is in: a reaction in a direct message is answered there as a
          direct message. *)
  ; message :
      channel_id:string ->
      ts:string ->
      (Slack_rest_client.conversations_replies_ok, string) result
  }

val read_deadline_sec : float
(** For each read from Slack made before an event is acknowledged: a
    reaction's reads, a writer's workspace, a channel's name. Slack waits 3
    seconds for the acknowledgement. *)
