(** Who wrote a piece of text a Keeper reads, and where that writer stands to
    the turn's principal: RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.1, §3.2 and §3.9.

    The standing is {!Outside_text_laws.standing_of}, proved in
    [proofs/outside_text]. This module gives it masc's persons and the account
    facts of one zone snapshot. Only {!slack_admission} also asks whether
    a writer may currently address the Keeper. *)

type person = Authz_types.User_id.t
type identity = (person, string) Outside_text_laws.identity
type principal = person Outside_text_laws.principal

val slack_writer :
  team_id:string option -> user_id:string option -> bot_id:string option -> identity
(** The writer of one Slack message. A message with a [bot_id] is an app's
    ([Bot_app]). Otherwise a non-blank [user_id] is the Slack account of the
    writer's workspace [team_id] ({!Slack_writer_team.of_message}); a blank
    or absent workspace is [None], an
    account no link or grant can find. A message with neither is
    [Unknown_writer]. *)

type facts
(** The account facts of one zone snapshot, for one Keeper in one place. *)

val read_facts :
  Runtime_account_access.keeper_access_environment ->
  keeper:string ->
  facts
(** One trusted snapshot for all rows of a page. Only a personal code
    grant confers guest standing, independent of the channel. *)

val account_fact :
  facts -> team:string -> user:string -> person Outside_text_laws.account_fact
(** What the snapshot says of one Slack account.
    - The exact active owner registration: [Linked (person, true)].
    - A live link whose unlink is held, or whose person is disabled or has a
      held revocation: [Linked (person, false)].
    - A current invitation for another account, including one linked to
      the same person as the owner: [Admitted_guest].
    - Otherwise, a personal link gives [Linked (person, true)] for a
      colleague, [Linked (person, false)] for an account that cannot act
      as the registered owner.
    - No link and no grant, and ids no link or grant can hold: [No_grant].
    - No snapshot: [Not_read]. *)

type writer =
  | Principal
  | Standing of Outside_text_laws.standing

val writer : facts -> principal -> identity -> writer
(** [Principal] when the identity is the principal; its standing otherwise. *)

val observation_current :
  facts -> keeper:string -> Keeper_continuation_channel.t -> bool
(** An observation can wake the operator only for its own Slack app and
    owner. It never grants direct access to the account writing the row. *)

val slack_admission :
  facts -> keeper:string -> Keeper_continuation_channel.t -> Slack_sender_access.decision
(** The sender and the reviewer are evaluated on a single trusted snapshot.
    [Zone_uncertain] preserves a failed read separately from a missing account
    environment. Neither can authorize a sender. *)

val linked_sender :
  facts -> sender_team_id:string option -> sender_user_id:string -> person option
(** A link and a personal invitation can coexist for the same Slack account. *)

val may_review :
  facts -> keeper:string -> principal:principal ->
  record:(person, string) Outside_text_laws.record_state -> identity ->
  (bool, Authz_zone.uncertain) result
(** Check an authenticated human's current authority over this Keeper and
    the session's writers on one snapshot. An uncertain read is an [Error].
    The identity comes from the authenticated transport, never from a name
    inside a tool argument. *)

val writer_label : writer -> string
(** [principal], or the standing in snake case: [linked_person], [guest],
    [stranger], [bot], [web], [addon_outside], [workspace_file], [unknown].
    The [writer] field of a read result carries it (§3.9). *)

val identity_to_json : identity -> Yojson.Safe.t
(** The stored form of an identity: an object whose [kind] names the
    constructor ([slack_account], [discord_account], [masc_person],
    [operator_console], [bot_app], [web_domain], [addon_output], [workspace],
    [unknown]) with the constructor's fields. A Slack account whose workspace
    is not known has [team] [null]. *)

val identity_of_json : Yojson.Safe.t -> (identity, string) result
(** The inverse of {!identity_to_json}. An unknown [kind], a missing field or
    a person id {!Authz_types.User_id.of_string} refuses is an error, never
    [Unknown_writer]: a row that does not decode is not a row that says it
    does not know. *)
