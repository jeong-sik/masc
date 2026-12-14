(* The owner of a Keeper lets a Slack person or channel talk to
   the Keeper here, and ends that. {!Authz_slack_guest_state.admits} says
   which live grant lets a Slack person in; nothing asks it yet when a Slack
   message arrives. *)

(** What the owner of a Keeper does to its Slack guests with the writer zone
    (user decision 2026-12-14): grant a Slack person or a Slack channel, or
    revoke a grant. The routes of {!Slack_guest_routes} call these; nothing
    here reads a request or talks to Slack.

    The zone checks each record with {!Authz_state.apply} inside its lock and
    refuses it with the reason of the state ([Commit_failed (Refused _)]), so
    who may write and what may be written are decided there
    ({!Authz_slack_guest_state}): the author is the active owner of a Person
    Keeper or an active Admin for an Operator Keeper, the Keeper has no live
    grant of the same guest, and a revoked grant is a live one. The
    revocation is a [Revoke] intent of the grant, which the zone writes to the
    external store before the record (design 8.2).

    A grant id is drawn here, and drawn again while the snapshot names it, at
    most {!attempts} times. *)

type error =
  | Id_not_drawn of Authz_id.error  (** [draw] gave a value that is not an id. *)
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error
      (** The zone says what it wrote. [Refused] is the reason of the state,
          and nothing was written. *)

val error_to_string : error -> string

(** Three. *)
val attempts : int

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

(** The live grants of the Keeper of [engine_name], in the order of their ids,
    in the state of one snapshot that the zone could be trusted for
    ({!Authz_zone.read}), whether or not a reduction holds them. *)
val grants
  :  Authz_zone.trusted
  -> engine_name:Authz_types.Engine_name.t
  -> (Authz_types.Slack_guest_grant_id.t * Authz_slack_guest_state.grant) list
