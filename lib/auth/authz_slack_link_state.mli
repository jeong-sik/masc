(* This is what the Slack link records of the authorization
   log add up to. A Slack account that a live link of this module names acts
   as the owner of the link through a Slack app. *)

(** The Slack accounts linked to people that the Slack link records of
    [authz.jsonl] add up to (user decision 2026-12-14). {!Authz_state} keeps
    one of these as its field and hands it every Slack link record of a
    bootstrapped log.

    {b Who may write.} An active human principal links a Slack account to
    themselves, an Admin too, and unlinks a link of their own. A service, the
    local operator, and the system authors write none of these records.

    {b One id.} A link id names one link for good: an unlinked link keeps its
    id, so a later link of the same Slack account takes another.

    {b One live link per Slack account.} A Slack account is a team id and a
    Slack user id together. It has at most one live link. One person may link
    several Slack accounts, one in each workspace for example.

    Whether the owner of a link is still active, and whether a reduction of
    the link or of its owner was given up, is for {!Authz_state} to check:
    principal records and the external store are not read here. *)

type link =
  { owner : Authz_types.User_id.t
  ; team_id : Authz_types.Slack_team_id.t
  ; slack_user_id : Authz_types.Slack_user_id.t
  }

type t

(** The registration of this Keeper's app. An unlink leaves it with the
    person who registered, who can register again with any Slack account of
    theirs. Another manager can take it over once the records say that this
    person no longer manages the Keeper. Check the live link and the principal
    before granting any access. *)
val registration : t -> Authz_types.Engine_name.t -> (Authz_types.Slack_link_id.t * link) option

val empty : t

(** Whether a link, live or unlinked, has this id. *)
val mem : t -> Authz_types.Slack_link_id.t -> bool

(** The live link with this id. An unlinked one is not found. *)
val find : t -> Authz_types.Slack_link_id.t -> link option

(** The live link of this Slack account, and its owner. *)
val link_of_account
  :  t
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> (Authz_types.Slack_link_id.t * Authz_types.User_id.t) option

(** Ends every live link of a person, when the principal is deleted. No
    unlink record is written: a deleted principal writes nothing, and the same
    id never joins again, so its Slack accounts are free to be linked by the
    person who joins in its place. The ids stay used. *)
val forget_owner : t -> Authz_types.User_id.t -> t

(** The live links of this person, in the order of their ids. *)
val links_of
  :  t
  -> Authz_types.User_id.t
  -> (Authz_types.Slack_link_id.t * link) list

type refusal =
  | Owner_registration_refused
  | Link_id_used of Authz_types.Slack_link_id.t
      (** The id names a link, live or unlinked. *)
  | Account_already_linked of Authz_types.Slack_link_id.t
      (** The Slack account has this live link. The refusal does not name its
          owner. *)
  | Linked_for_another of
      { author : Authz_types.User_id.t
      ; user_id : Authz_types.User_id.t
      }
      (** A person links a Slack account only to themselves, an Admin too. *)
  | User_not_active of Authz_types.User_id.t
      (** No active principal has this id: it never joined, or it is disabled
          or deleted. *)
  | Not_a_human of Authz_types.Principal.t  (** A service links no Slack account. *)
  | Not_a_link_author of Authz_records.Author.t
      (** The local operator or a system author, which {!Authz_record.admits}
          does not let write a Slack link record. *)
  | Not_linked of Authz_types.Slack_link_id.t
      (** No live link has this id: none was made, or it was unlinked. *)
  | Not_the_owner of Authz_types.Slack_link_id.t
      (** The live link is another person's. A route answers it as it answers
          {!Not_linked}. *)

val refusal_to_string : refusal -> string

(** What a person is to a Keeper. *)
type management =
  | Not_managing  (** By the records. *)
  | Held
      (** By the records they manage it, and a revocation of the person was
          given up before it reached the log. *)
  | Managing

(** What one Slack link record does to the links. [is_active] says whether a
    human principal is there and active. [management] decides a registration
    alone. Without it nobody can register. *)
val apply
  :  ?management:(Authz_types.User_id.t -> Authz_types.Engine_name.t -> management)
  -> t
  -> author:Authz_records.Author.t
  -> is_active:(Authz_types.User_id.t -> bool)
  -> Authz_slack_link_event.t
  -> (t, refusal) result
