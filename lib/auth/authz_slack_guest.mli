(* The owner of a Keeper lets a Slack person or channel talk to
   the Keeper here, and ends that, and {!admits} says which grant lets a
   Slack person in. Nothing asks {!admits} yet when a Slack message
   arrives. *)

(** What the owner of a Keeper does to its Slack guests with the writer zone
    (user decision 2026-12-14): grant a Slack person or a Slack channel, or
    revoke a grant. The routes of {!Slack_guest_routes} call these; nothing
    here reads a request or talks to Slack.

    The zone checks each record with {!Authz_state.apply} inside its lock and
    refuses it with the reason of the state ([Commit_failed (Refused _)]), so
    who may write and what may be written are decided there
    ({!Authz_slack_guest_state}): the author is the active owner of a Person
    Keeper or an active Admin for an Operator Keeper, the Keeper has no live
    grant of the same guest, and only a live grant is revoked. The
    revocation is a [Revoke] intent of the grant, which the zone writes to the
    external store before the record (design 8.2).

    A grant id is drawn here, and drawn again while the snapshot names it, at
    most three times. *)

type error =
  | Id_not_drawn of Authz_id.error  (** [draw] gave a value that is not an id. *)
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error
      (** The zone says what it wrote. [Refused] is the reason of the state,
          and nothing was written. *)

val error_to_string : error -> string

(** [grant zone ~author ~engine_name ~subject ~draw] lets [subject] talk to
    the Keeper of [engine_name], as the human principal [author], and gives
    the id of the grant. [draw ()] gives the text of the id, which
    {!Authz_id} takes when it is 1 to 255 bytes of ASCII letters, digits,
    [.], [_], [:] and [-], and not [.] or [..]. The server draws 64 random
    lowercase hex characters ({!Random_id.hex} of 32 bytes). *)
val grant
  :  Authz_zone.t
  -> author:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> subject:Authz_slack_guest_event.subject
  -> draw:(unit -> string)
  -> (Authz_types.Slack_guest_grant_id.t, error) result

(** [revoke zone ~author grant_id] ends a live grant, as the human principal
    [author]. *)
val revoke
  :  Authz_zone.t
  -> author:Authz_types.User_id.t
  -> Authz_types.Slack_guest_grant_id.t
  -> (unit, error) result

(** A Slack channel as a message names it: the workspace that holds the
    channel, and its id. Through Slack Connect that workspace may be another
    than the workspace of the person who writes. *)
type channel =
  { channel_team_id : Authz_types.Slack_team_id.t
  ; channel_id : Authz_types.Slack_channel_id.t
  }

(** Why {!admits} lets nobody in. *)
type refusal =
  | Not_a_guest
      (** No live grant of the Keeper names the person or the channel. *)
  | Person_grant_revocation_pending of Authz_types.Slack_guest_grant_id.t
      (** Every grant that names the person or the channel is held: its
          revocation was given up before it reached the log (design 8.3).
          The owner closes the block by revoking again. This is the grant
          that names the person, which stays live, so no other grant can
          name them until it ends. *)
  | Channel_grant_revocation_pending of Authz_types.Slack_guest_grant_id.t
      (** As [Person_grant_revocation_pending], with no grant that names
          the person: this is the held grant that names the channel. A
          grant that names the person would still let them in. *)
  | Owner_inactive of Authz_types.User_id.t
      (** The owner of the Person Keeper is disabled or deleted. *)
  | Owner_revocation_pending of Authz_types.User_id.t
      (** A revocation of the owner of the Person Keeper was given up before
          it reached the log. *)

val refusal_to_string : refusal -> string

(** The grant that lets the Slack person [team_id] and [slack_user_id], who
    writes in [channel], talk to the Keeper of [engine_name], in the state of
    one snapshot that the zone could be trusted for ({!Authz_zone.read}).
    [channel] is [None] for a message that names no channel.

    For a Person Keeper the owner is asked first: a disabled or deleted owner,
    or one whose revocation is held, lets nobody in. An Operator Keeper has no
    owner to ask. Then the person's own live grant comes first, and a live
    grant of the channel second, each skipped while its revocation is held. *)
val admits
  :  Authz_zone.trusted
  -> engine_name:Authz_types.Engine_name.t
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> channel:channel option
  -> (Authz_types.Slack_guest_grant_id.t, refusal) result

(** The people who may grant the Slack guests of the Keeper of [engine_name]
    in the state of one trusted snapshot, as the zone judges a grant they
    write: the owner of a Person Keeper, or every Admin on an Operator
    Keeper, while active, in the order of their ids. Empty for a Keeper the
    state does not know. A held revocation of one of them is not checked
    here: the zone refuses their grant when it is written. *)
val granters
  :  Authz_zone.trusted
  -> engine_name:Authz_types.Engine_name.t
  -> Authz_types.User_id.t list
