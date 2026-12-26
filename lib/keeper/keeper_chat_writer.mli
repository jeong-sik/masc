(** Who is on the other end of a chat route: the person who wrote the message
    it names, as the access zone judges them. *)

type t = Authz_types.User_id.t Slack_turn_admission_laws.writer

val of_route : keeper_name:string -> Keeper_continuation_channel.t option -> t
(** Read the zone now: {!Slack_sender_access.decide_saved} for a Slack route's
    sender and place. A route that is not Slack's is [Not_slack] and reads
    nothing.

    The input speaker, turn owner and principal share one reading at
    turn opening. [Keeper_outside_text.check] rechecks the sender before
    each direct Slack tool call. *)

val for_queued_turn :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_name:string ->
  Keeper_continuation_channel.t ->
  (t, Slack_app.token_error) result
(** Wait for Slack app discovery or re-verification before taking the
    turn's one sender snapshot. Check the original saved registration.
    Use only on the worker running the queued operation. Other channels
    proceed immediately. *)

(** Reasons for withholding a post from the current conversation. *)
type no_posts =
  | To_a_guest
      (** A guest is answered through the Keeper's answer cable and in no other
          way. *)
  | To_someone_refused
      (** The Keeper does not answer the writer: a guest let out, or a person
          who may no longer talk to it. *)
  | To_someone_unread  (** The zone could not be read. *)

val takes_posts :
  keeper_name:string -> Keeper_continuation_channel.t option -> (t, no_posts) result
(** Whether a post the Keeper writes itself may go into the conversation of the
    route, and to whom. Direct requests require the current owner. An operator
    may post after a channel observation only when its original registration
    still holds, and the writer is then that registered owner. Missing
    authority and stale invitations refuse the post. *)

type release_post =
  Keeper_continuation_channel.t -> draft:string -> (unit, string) result
(** Asked of a text the Keeper writes into the conversation of the route,
    right before it goes. A text that is the turn's answer passes the
    conversation's answer cable like a chat adapter's reply. [Ok ()] is the
    only leave to send [draft], and [Error] says why it stays. A turn is given
    one with its context ({!Keeper_connector_answer.release_post}), because the
    cables are read above the tools. *)
