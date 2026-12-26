(** What a chat operation's record says about sending its answer to an outside
    channel (Slack, Discord, Telegram, iMessage). The send itself is not
    repeatable, so its beginning is written before its first byte leaves and
    its confirmation once the channel took all of it. *)

type answer = { turn_ref : string option }
(** The turn whose answer goes out. [None] when the run ended without saying
    which turn it was. *)

type t = private
  | Not_begun
  | Begun of answer
      (** The channel may have the answer, or a part of it, or nothing. *)
  | Confirmed of answer

val not_begun : t

type change =
  | Begin of answer
  | Confirm

val transition : t -> change -> (t, string) result
(** [Begin] is refused once a send began: that is what keeps an answer from
    going out twice. *)

val to_json : t -> Yojson.Safe.t option
(** [None] for [Not_begun]: the record then has no such field. *)

val of_json : Yojson.Safe.t -> (t, string) result
