(* A person links their Slack account to themselves here. A
   live link lets that Slack account act as the person through a Slack app. *)

(** What a person does to their Slack links with the writer zone (user
    decision 2026-12-14): link a Slack account to themselves, or unlink one.
    The sign-in with Slack calls these; nothing here reads a request or talks
    to Slack.

    The zone checks each record with {!Authz_state.apply} inside its lock and
    refuses it with the reason of the state ([Commit_failed (Refused _)]), so
    who may write and what may be written are decided there
    ({!Authz_slack_link_state}): the author is an active person who links
    only to themselves, the Slack account has no live link, and an unlinked
    link is a live one of its author. The unlink is a [Revoke] intent of the
    link, which the zone writes to the external store before the record
    (design 8.2).

    A link id is drawn here, and drawn again while the snapshot names it, at
    most {!attempts} times.

    {!active_link} and {!owner} read who a Slack account acts as in a
    snapshot the zone could be trusted for. *)

type error =
  | Id_not_drawn of Authz_id.error  (** [draw] gave a value that is not an id. *)
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error
      (** The zone says what it wrote. [Refused] is the reason of the state,
          and nothing was written. *)

val error_to_string : error -> string

(** Three. *)
val attempts : int

(** [link zone ~person ~draw account] links [account] to [person], as the human principal [person], and gives the id
    of the link. [draw ()] gives the text of the id, which {!Authz_id} takes
    when it is 1 to 255 bytes of ASCII letters, digits, [.], [_], [:] and
    [-], and not [.] or [..]. The server draws 64 random lowercase hex
    characters ({!Random_id.hex} of 32 bytes).

    The account is one that Slack vouched for ({!Slack_account.t}): a link
    lets that Slack account act as [person] through a Slack app, so a team
    id and a user id that a request wrote must never name it. *)
val link
  :  Authz_zone.t
  -> person:Authz_types.User_id.t
  -> draw:(unit -> string)
  -> Slack_account.t
  -> (Authz_types.Slack_link_id.t, error) result

(** For a sign-in callback, check the sealed session under the writer
    locks ({!Authz_zone.commit_if}). [Ok (Error reason)] means the guard
    refused the write. A personal sign-in cannot claim a Keeper. *)
val link_if
  :  Authz_zone.t
  -> person:Authz_types.User_id.t
  -> guard:(Authz_state.t -> at_ms:int -> (unit, 'reason) result)
  -> draw:(unit -> string)
  -> Slack_account.t
  -> ((Authz_types.Slack_link_id.t, 'reason) result, error) result

(** Atomic first ownership of this Keeper by an account Slack vouched for:
    the one that signed in for this Keeper, or the one that sent this
    Keeper's app an owner code ({!Slack_account.Owner_codes}). Neither a
    generic account link nor a link code claims it.
    [guard] checks both the installation and the session that asked under
    the writer locks, including when reusing an existing personal link. *)
val register_owner
  :  Authz_zone.t
  -> person:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> app_id:Authz_types.Slack_app_id.t
  -> guard:(Authz_state.t -> at_ms:int -> (unit, 'reason) result)
  -> draw:(unit -> string)
  -> Slack_account.t
  -> ((Authz_types.Slack_link_id.t, 'reason) result, error) result

(** [unlink zone ~person link_id] ends a live link of [person], as the human
    principal [person]. *)
val unlink
  :  Authz_zone.t
  -> person:Authz_types.User_id.t
  -> Authz_types.Slack_link_id.t
  -> (unit, error) result

(** Why a Slack account acts as nobody. [Not_linked] asks the person to link
    their account; the others refuse. *)
type owner_refusal =
  | Not_linked  (** No live link names the Slack account. *)
  | Link_revocation_pending of Authz_types.User_id.t
      (** An unlink of the link was given up before it reached the log
          (design 8.3). The link still names this person. *)
  | Principal_inactive of Authz_types.User_id.t
      (** The owner of the link is disabled. A deleted owner has no live link
          and is [Not_linked]. *)
  | Principal_revocation_pending of Authz_types.User_id.t
      (** A revocation of the owner was given up before it reached the log
          (design 8.3): the owner is still active in the state, and a sign-in
          refuses them for the same block ({!Authz_login.Blocked}). *)

val owner_refusal_to_string : owner_refusal -> string

(** The link id and the person the Slack account acts as, in a snapshot that
    the zone could be trusted for ({!Authz_zone.read}), with the checks of a
    browser session ({!Authz_browser_session.authenticate}): the link is live
    and not held, and its owner is active and not held. A zone whose files
    stopped or disagree gives no such snapshot, so no Slack account acts on
    one. *)
val active_link
  :  Authz_zone.trusted
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> (Authz_types.Slack_link_id.t * Authz_types.User_id.t, owner_refusal) result

(** The person from {!active_link}, when the caller needs no link id. *)
val owner
  :  Authz_zone.trusted
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> (Authz_types.User_id.t, owner_refusal) result
