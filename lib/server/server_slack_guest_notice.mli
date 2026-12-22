(** What a Keeper's Slack guest is told (RFC a-keeper-answers-its-slack-guests
    §3.2, §3.6). The gateway and the guest walk runner both tell a guest only
    one of these, so every word a guest reads is written here or by the
    sender gate. *)

(** The sender gate's notice for a writer it turns away on the turn path
    ({!Server_slack_sender_gate.verdict}). Only {!turned_away} makes one. *)
type refusal

type t =
  | Cannot_answer
      (** The walk could not answer, the runtime refused it, or no runner is
          running to answer now (§3.2, §3.3). *)
  | Thread_too_long  (** The input was over the runtime's limit, in a channel thread (§3.2). *)
  | Direct_message_too_long
      (** The input was over the runtime's limit, in a direct message: the
          conversation is the whole channel, so a new thread does not start
          a new one. *)
  | Answer_too_long  (** No representation of the answer fits one message. *)
  | No_text  (** The message had no text, such as one that only carries a file. *)
  | Turned_away of refusal  (** Judged again, the guest is no longer let in. *)

(** The gate's notice for [verdict], when it turns the writer away with
    one. *)
val turned_away
  :  Server_slack_sender_gate.takes_guests Server_slack_sender_gate.verdict
  -> t option

val text : t -> string
