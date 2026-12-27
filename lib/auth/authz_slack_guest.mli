(** Slack invitations. [grant] records a redeemed code in the writer zone.
    Only a [By_code] record for the current OAuth owner can admit a writer. *)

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
  -> (Authz_types.Slack_guest_grant_id.t, Authz_write.error) result

(** [revoke zone ~author grant_id] ends a live grant, as the human principal
    [author]. *)
val revoke
  :  Authz_zone.t
  -> author:Authz_types.User_id.t
  -> Authz_types.Slack_guest_grant_id.t
  -> (unit, Authz_write.error) result

type refusal =
  | Not_a_guest
  | Person_grant_revocation_pending of Authz_types.Slack_guest_grant_id.t
  | Owner_inactive of Authz_types.User_id.t
      (** The owner of the Person Keeper is disabled or deleted. *)
  | Owner_revocation_pending of Authz_types.User_id.t
      (** A revocation of the owner of the Person Keeper was given up before
          it reached the log. *)

val refusal_to_string : refusal -> string

(** A Slack person whom a code of the Keeper's registration in force let in. *)
type guest =
  { grant_id : Authz_types.Slack_guest_grant_id.t
  ; team_id : Authz_types.Slack_team_id.t
  ; slack_user_id : Authz_types.Slack_user_id.t
        (** Only the registered owner is shown the two Slack ids
            ({!Slack_guest_routes.list}). *)
  ; let_in : Authz_slack_guest_state.let_in
  ; admitted : bool
        (** Whether the grant admits the person now. [false] while a revocation
            of it is held, because its record did not reach the log (design
            8.3). Revoking the grant again closes that. *)
  }

(** The guests of a Keeper, in the order of the ids of their grants. None while
    no registration is in force, and none for a historical subject or a code of
    an earlier registration: those grants admit nobody. It does not ask whether
    the Keeper's app is connected now. *)
val guests
  :  Authz_state.t
  -> engine_name:Authz_types.Engine_name.t
  -> guest list

(** Match the sender's exact Slack team and user among {!guests}. A channel
    gives no authority. Only an active registration and its current code grant
    are accepted, on the same trusted snapshot. *)
val admits
  :  Authz_zone.trusted
  -> engine_name:Authz_types.Engine_name.t
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> (Authz_types.Slack_guest_grant_id.t, refusal) result

(** Only the Keeper's registered Slack owner may open its guest path.
    A missing, inactive or suspended owner confers no authority. *)
val granters
  :  Authz_zone.trusted
  -> engine_name:Authz_types.Engine_name.t
  -> Authz_types.User_id.t list

(** Keepers whose current owner is [principal] and whose verified app and
    workspace have at least one active code grant. Historical grants and
    held revocations do not identify an active guest path. *)
val current_keepers
  :  Authz_zone.trusted
  -> principal:Authz_types.Principal.t
  -> installation:(Authz_types.Engine_name.t -> (string * string) option)
  -> Authz_types.Engine_name.t list
