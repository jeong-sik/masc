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

(** [link zone ~person ~draw ~team_id ~slack_user_id] links the Slack account
    to [person], as the human principal [person], and gives the id of the
    link. [draw ()] gives 32 random lowercase hex characters for the id
    ({!Random_id.hex} in the server). *)
val link
  :  Authz_zone.t
  -> person:Authz_types.User_id.t
  -> draw:(unit -> string)
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> (Authz_types.Slack_link_id.t, error) result

(** [unlink zone ~person link_id] ends a live link of [person], as the human
    principal [person]. *)
val unlink
  :  Authz_zone.t
  -> person:Authz_types.User_id.t
  -> Authz_types.Slack_link_id.t
  -> (unit, error) result
