(** Who is on the other end of a chat route: the person who wrote the message
    it names, as the access zone judges them. *)

type t = Authz_types.User_id.t Slack_turn_admission_laws.writer

val of_route : keeper_name:string -> Keeper_continuation_channel.t option -> t
(** Read the zone now: {!Slack_sender_access.decide_saved} for a Slack route's
    sender and place. A route that is not Slack's is [Not_slack] and reads
    nothing.

    A turn is judged by one such read, made when it opens (RFC
    connector-requests-and-human-approval §3.2): the input speaker,
    the turn owner and the principal all take the value the server read. *)

val for_queued_turn :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_name:string ->
  Keeper_continuation_channel.t ->
  (t, Slack_app.token_error) result
(** Wait for Slack app discovery or re-verification before taking the
    turn's one sender snapshot. Check the original saved registration.
    Use only on the worker running the queued operation. Other channels
    proceed immediately. *)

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
    route. Direct requests require the current owner. An operator may
    post after a channel observation only when its original registration
    still holds. Missing authority and stale invitations refuse the post. *)
