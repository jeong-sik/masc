(** Who may answer a question asked in a Discord conversation (RFC
    a-keeper-asks-in-discord-and-edits-its-own-post D3).

    A question's [continuation] says only where the answer goes back. Who may
    answer it in Discord is a separate fact of the turn that asked, fixed when
    that turn is built and kept on the question's record: the record is the
    authority, the Discord message only shows it.

    The Discord user id of the person who wrote the turn's message is not
    enough. A Wake row also carries its author, and that person never called
    the Keeper. Only a message that passed the binding's trigger policy
    (mention, reply to the bot, message in a thread, the operator's
    [user_only] person, or anyone under [all]) opens a Discord chat
    operation, so only such a turn names someone. *)

type t =
  | Triggered_by of string
      (** The turn was a Discord chat operation. The value is the Discord user
          id of the author whose message passed the trigger and opened it. *)
  | Not_triggered
      (** The turn was woken by the event queue: a Wake row, a schedule, a tool
          result, an approval, an answer or a fork result. Nobody in the
          channel called the Keeper for it. *)

val of_turn :
  turn_kind:Turn_record.turn_kind -> Keeper_continuation_channel.t option -> t option
(** The origin of a turn, from how it was built. [None] when the turn's
    conversation is not a Discord one.

    A [Direct] turn with a Discord conversation is a chat operation: only a
    message that passed the trigger makes one, and a chat batch shares one
    route, author included, so its author is the route's [user_id]. An
    [Autonomous] turn is one the event queue woke. *)

val equal : t -> t -> bool

val to_yojson : t -> Yojson.Safe.t

val of_yojson : Yojson.Safe.t -> (t, string) result
(** Reads only what {!to_yojson} writes. An unknown kind, a missing, extra or
    repeated field, or a blank user id is an error. *)
