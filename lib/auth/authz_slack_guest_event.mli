(** The immutable authorization log records a redeemed invitation with
    [event=invited], its exact [owner_link], Keeper and Slack account.
    [Person] and [Channel] records remain readable for log integrity and
    revocation. Neither is evidence that the account redeemed a code. *)
type subject =
  | By_code of
      { owner_link : Authz_types.Slack_link_id.t
      ; team_id : Authz_types.Slack_team_id.t
      ; slack_user_id : Authz_types.Slack_user_id.t
      }
  | Person of
      { team_id : Authz_types.Slack_team_id.t
      ; slack_user_id : Authz_types.Slack_user_id.t
      }
      (** A direct grant does not carry code provenance. *)
  | Channel of
      { team_id : Authz_types.Slack_team_id.t
      ; channel_id : Authz_types.Slack_channel_id.t
      }
      (** A channel record never establishes personal access. *)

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
  | Invalid_owner_link of Authz_id.error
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
