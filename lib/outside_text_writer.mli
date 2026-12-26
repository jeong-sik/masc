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

val discord_author :
  bot_user_id:string option -> Yojson.Safe.t -> (Outside_text_laws.poster * string) option
(** The author of one Discord message object, with the id Discord gives them.
    [bot_user_id] is the account the Keeper posts with; without it that
    account's messages are an app's. Discord marks an app in [author.bot] or
    with a [webhook_id] on the message. [None] when the message names no
    author. {!Outside_text_laws.discord_writer} gives its writer. *)

val discord_member : Yojson.Safe.t -> (Outside_text_laws.poster * string) option
(** The account of one server member object, as {!discord_author} reads an
    author. *)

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

val managers : facts -> person Outside_text_laws.managers
(** Who may order the Keeper the facts were read for ({!Keeper_access.check}).
    The one source of whose words ask nothing, which approvals still hold and
    who may answer them. The console manages only an installation that runs
    without accounts. Records that could not be read name nobody. *)

type writer =
  | Principal
  | Manager
  | Standing of Outside_text_laws.standing

val writer : facts -> principal -> identity -> writer
(** [Principal] when the identity is the principal, [Manager] when it is
    another person who may order this Keeper, its standing otherwise. A turn
    the host opened has no principal, and its Keeper's owner is a [Manager]
    there. *)

val uncertain : facts -> bool
(** The accounts could not be read just now. Whose words the session holds
    cannot be told, so a question is neither put nor settled on these facts. *)

val observation_current :
  facts -> keeper:string -> Keeper_continuation_channel.t -> bool

val owner_delivery : facts -> Keeper_continuation_channel.t -> bool
(** The scheduled result carries a registration issued to this Keeper's
    reserved owner, for the same account and workspace. The recipient is
    still subject to the live Slack delivery checks. *)

val slack_admission :
  facts -> keeper:string -> Keeper_continuation_channel.t -> Slack_sender_access.decision
(** The sender and the reviewer are evaluated on a single trusted snapshot.
    [Zone_uncertain] preserves a failed read separately from a missing account
    environment. Neither can authorize a sender. *)

val linked_sender :
  facts -> sender_team_id:string option -> sender_user_id:string -> person option
(** A link and a personal invitation can coexist for the same Slack account. *)

val handed :
  facts -> (person, string) Outside_text_laws.record_state -> identity list
(** The writers a reply of this Keeper brings to the Keeper that asked for it
    ({!Outside_text_laws.handed_record}): its session's record, where an
    account that is [Linked (person, true)] here goes as that person. The
    registration and the link say whose account it is, so unlike
    {!account_fact} this does not need the Keeper's app to be open. Without a
    snapshot every account goes as recorded. *)

type slack_review_authority =
  | Slack_owner of string
  | Not_slack_owner
  | Slack_app_verifying
  | Authority_unavailable

val slack_owner_registration : facts -> keeper:string -> string option
(** Current, private owner binding. The sender's invitation has its own
    registration and is never a substitute for this binding. *)

val slack_review_authority : facts -> keeper:string -> identity -> slack_review_authority
(** A registered owner may answer in MASC or with the exact registered
    Slack account. Only [Slack_owner] carries an active registration. *)

type review_authority = Keeper_manager | Registered_slack_owner

val review_status :
  facts -> keeper:string -> authority:review_authority ->
  record:(person, string) Outside_text_laws.record_state -> identity ->
  Outside_text_laws.reviewer_status
(** Check an authenticated human's current authority over this Keeper on one
    snapshot. [Keeper_manager] accepts whoever {!managers} names, their
    own words in the session included, and nobody while the session's record
    cannot be read. A pending verification keeps the original decision
    intact. The identity comes from the authenticated transport, never from a
    name inside a tool argument. *)

val writer_label : writer -> string
(** [principal], [manager], or the standing in snake case: [linked_person], [guest],
    [stranger], [bot], [web], [addon_outside], [workspace_file], [unknown].
    The [writer] field of a read result carries it (§3.9). *)

val identity_kind : identity -> string
val identity_to_json : identity -> Yojson.Safe.t
val identity_of_json : Yojson.Safe.t -> (identity, string) result
(** {!Outside_text_identity.kind}, {!Outside_text_identity.to_json} and its
    inverse {!Outside_text_identity.of_json}. *)
