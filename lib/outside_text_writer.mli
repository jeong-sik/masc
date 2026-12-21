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
  place:Slack_sender_access.place ->
  facts
(** Reads the zone once. Without a snapshot every account fact is [Not_read]:
    no access environment, a zone that could not be trusted, or an
    installation that runs without accounts ([Test_operator_access], or a mode
    of [Off] or [Not_bootstrapped]). [keeper] is the engine name whose guest
    grants count. [place] is where the text read was written, not where the
    turn came from: a grant of a channel admits the writers of that channel
    only. *)

val slack_admission :
  facts -> keeper:string -> sender_team_id:string option -> sender_user_id:string ->
  place:Slack_sender_access.place -> Slack_sender_access.decision
(** Judge the requester's admission on the same snapshot as {!may_review}.
    A disabled account check, a missing environment and an unreadable zone
    have distinct admission decisions even though their writer facts are all
    [Not_read]. *)

val at_place : facts -> place:Slack_sender_access.place -> facts
(** The same snapshot for text written in [place]. A read of rows from many
    places reads the zone once and asks each row at its own place. *)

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
