(** Who is on the other end of a chat route: the person who wrote the message
    it names, as the access zone judges them. *)

type t = Authz_types.User_id.t Slack_turn_admission_laws.writer

val of_route : keeper_name:string -> Keeper_continuation_channel.t option -> t
(** Read the zone now: {!Slack_sender_access.decide} for a Slack route's
    sender and place. A route that is not Slack's is [Not_slack] and reads
    nothing.

    A turn is judged by one such read, made when it opens (RFC
    connector-requests-and-human-approval §3.2): the input speaker,
    the turn owner and the principal all take the value the server read. *)

val for_queued_turn : keeper_name:string -> Keeper_continuation_channel.t -> t
(** An old non-guest request cannot acquire a later guest invitation. *)

(** Why the Keeper's own posts stay out of a conversation (RFC
    connector-requests-and-human-approval §3.5). *)
type no_posts =
  | To_a_guest
      (** A guest is answered through the Keeper's answer cable and in no other
          way. *)
  | To_someone_refused
      (** The Keeper does not answer the writer: a guest let out, or a person
          who may no longer talk to it. *)
  | To_someone_unread  (** The zone could not be read. *)

val takes_posts :
  keeper_name:string -> Keeper_continuation_channel.t option -> (unit, no_posts) result
(** Whether a post the Keeper writes itself may go into the conversation of the
    route, by who {!of_route} says is there now. An installation that does not
    judge Slack writers takes them all.

    So does a Slack route that names no workspace of its writer. The gate lets
    a guest in by the account their message names
    ({!Slack_sender_access.account}), so a guest's route always names one. The
    route without one is that of a channel message which did not call the
    Keeper: it wakes a turn whose only way to answer is a post. *)
