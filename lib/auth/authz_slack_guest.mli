(** Slack invitations. [grant] records a redeemed code in the writer zone.
    Only a [By_code] record for the current registered owner can admit a writer. *)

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

type refusal =
  | Not_a_guest
  | Person_grant_revocation_pending of Authz_types.Slack_guest_grant_id.t
  | Owner_inactive of Authz_types.User_id.t
      (** The owner of the Person Keeper is disabled or deleted. *)
  | Owner_revocation_pending of Authz_types.User_id.t
      (** A revocation of the owner of the Person Keeper was given up before
          it reached the log. *)

val refusal_to_string : refusal -> string

(** Match the sender's exact Slack team and user. A channel gives no
    authority. Only an active registration and its current code grant
    are accepted, on the same trusted snapshot. *)
val admits
  :  Authz_zone.trusted
  -> engine_name:Authz_types.Engine_name.t
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> (Authz_types.Slack_guest_grant_id.t, refusal) result

(** Only the active, registered owner of this Keeper can issue codes. *)
val granters
  :  Authz_zone.trusted
  -> engine_name:Authz_types.Engine_name.t
  -> Authz_types.User_id.t list
