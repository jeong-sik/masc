(* This module writes and reads the body of the record that
   lets a Slack person or a Slack channel talk to a Keeper without a masc
   account, or ends that grant. *)

(** The body of a record of a Slack guest grant (user decision 2026-12-14):
    the owner of a Keeper lets one Slack person, or everyone who writes in
    one Slack channel, talk to the Keeper through its Slack app, with no masc
    account. A revocation ends the grant.

    {b Body.} An object whose first member is [event]. A grant to a person is
    [{"event":"granted","grant_id":...,"engine_name":...,"team_id":...,"slack_user_id":...}],
    a grant to a channel is
    [{"event":"granted_channel","grant_id":...,"engine_name":...,"team_id":...,"channel_id":...}],
    and a revocation is [{"event":"revoked","grant_id":...}], with the members
    in this order and every member a string. [engine_name] names the Keeper.
    For a person, [team_id] and [slack_user_id] are the workspace and the id
    Slack gives the person, the same pair a Slack link holds. For a channel,
    [team_id] is the workspace that holds the channel and [channel_id] the id
    Slack gives it ({!Authz_types.Slack_channel_id}). The labels are on disk
    and renaming one orphans every record written with it. A body with other
    members, the same members in another order, or a member of another type
    is refused.

    This module does not know who may write the record ({!Authz_record.admits}
    and {!Authz_state} decide that), whether the Keeper is there, nor in which
    order the events may come. *)

(** Who a grant lets talk to the Keeper. *)
type subject =
  | Person of
      { team_id : Authz_types.Slack_team_id.t
      ; slack_user_id : Authz_types.Slack_user_id.t
      }
      (** One Slack person, by their own workspace and id. *)
  | Channel of
      { team_id : Authz_types.Slack_team_id.t
      ; channel_id : Authz_types.Slack_channel_id.t
      }
      (** Everyone who writes in this channel. Slack decides who is a member
          of it, members of another workspace through Slack Connect
          included. *)

type t =
  | Granted of
      { grant_id : Authz_types.Slack_guest_grant_id.t
      ; engine_name : Authz_types.Engine_name.t  (** The Keeper the guest talks to. *)
      ; subject : subject
      }
  | Revoked of { grant_id : Authz_types.Slack_guest_grant_id.t }

(** Whether two subjects name the same person, or the same channel, of the
    same workspace. *)
val equal_subject : subject -> subject -> bool

(** The body of the record. The error cannot come from a value of {!t}: the
    labels and the ids are ASCII. It is returned because {!Authz_body.t} can
    only be made through functions that check. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

(** Why a body is not the body of a Slack guest record. *)
type error =
  | Not_an_object
  | Unknown_event of string  (** The first member is [event], but not a label of it. *)
  | Wrong_members
      (** An object, but not exactly the members of one event, in their order,
          each a string. *)
  | Invalid_grant_id of Authz_id.error
  | Invalid_engine_name of Authz_id.error
  | Invalid_team_id of Authz_id.error
  | Invalid_slack_user_id of Authz_id.error
  | Invalid_channel_id of Authz_id.error

val error_to_string : error -> string

(** Reads a body. The first check that fails is the result: it is an object,
    its first member names an event, its members are those of that event, the
    grant id is one, and then, for a grant, the engine name, the team id, and
    the Slack user id or the channel id are ones. *)
val of_body : Authz_body.t -> (t, error) result
