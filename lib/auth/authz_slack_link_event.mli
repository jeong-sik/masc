(* This module writes and reads the body of the record that
   links a Slack account to a person, or unlinks it. A Slack account that a
   live link names acts as that person through a Slack app. *)

(** The body of a record of a Slack account link (user decision 2026-12-14):
    a Slack account that a person linked to themselves, or a link they ended.

    {b Body.} An object whose first member is [event]. A link is
    [{"event":"linked","link_id":...,"user_id":...,"team_id":...,"slack_user_id":...}]
    and a Keeper registration has event [keeper_owner] followed by the
    same account fields, then [keeper] and [app_id]. An unlink is [{"event":"unlinked","link_id":...}], with the members in
    this order and every member a string. [team_id] and [slack_user_id] are
    the ids Slack gives the workspace and the user ({!Authz_types.Slack_team_id},
    {!Authz_types.Slack_user_id}). The labels are on disk and renaming one
    orphans every record written with it. A body with other members, the same
    members in another order, or a member of another type is refused.

    This module does not know who may write the record ({!Authz_record.admits}
    and {!Authz_state} decide that), nor in which order the events may come. *)

type t =
  | Linked of
      { link_id : Authz_types.Slack_link_id.t
      ; user_id : Authz_types.User_id.t  (** The person the Slack account acts as. *)
      ; team_id : Authz_types.Slack_team_id.t
      ; slack_user_id : Authz_types.Slack_user_id.t
      }
  | Registered of
      { engine_name : Authz_types.Engine_name.t
      ; app_id : Authz_types.Slack_app_id.t
      ; link_id : Authz_types.Slack_link_id.t
      ; user_id : Authz_types.User_id.t
      ; team_id : Authz_types.Slack_team_id.t
      ; slack_user_id : Authz_types.Slack_user_id.t
      }
  | Unlinked of { link_id : Authz_types.Slack_link_id.t }

val link_id : t -> Authz_types.Slack_link_id.t
val equal : t -> t -> bool

(** The body of the record. The error cannot come from a value of {!t}: the
    labels and the ids are ASCII. It is returned because {!Authz_body.t} can
    only be made through functions that check. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

(** Why a body is not the body of a Slack link record. *)
type error =
  | Not_an_object
  | Unknown_event of string  (** The first member is [event], but not a label of it. *)
  | Wrong_members
      (** An object, but not exactly the members of one event, in their order,
          each a string. *)
  | Invalid_keeper of Authz_id.error
  | Invalid_app_id of Authz_id.error
  | Invalid_link_id of Authz_id.error
  | Invalid_user_id of Authz_id.error
  | Invalid_team_id of Authz_id.error
  | Invalid_slack_user_id of Authz_id.error

val error_to_string : error -> string

(** Reads a body. The first check that fails is the result: it is an object,
    its first member names an event, its members are those of that event, the
    link id is one, and then, for a link, the user id, the team id, and the
    Slack user id are ones. *)
val of_body : Authz_body.t -> (t, error) result
