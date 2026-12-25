(** Whom a Keeper turn works for: RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.2.

    The principal is fixed once, when the turn opens, from who spoke and
    whose Keeper runs the turn. The proved {!Outside_text_laws.speaker_of}
    names the speaker, and {!Outside_text_laws.principal_of} gives the
    principal. Text the principal wrote has no standing; every other writer
    has one ({!Outside_text_writer}). *)

type principal = Outside_text_writer.principal

val speaker :
  walk_owner:Keeper_walk_owner.walk_owner ->
  input_speaker:Keeper_input_speaker.t ->
  dashboard_sender:Authz_types.User_id.t option ->
  accounts_off:(unit -> bool) ->
  chat_writer:Keeper_chat_writer.t Lazy.t ->
  Authz_types.User_id.t Outside_text_laws.speaker
(** Who spoke, as the laws name it. The host gives the owner of the turn and
    what the input says; {!Outside_text_laws.speaker_of} decides.
    - A person's Keeper turn ([Person_keeper_turn]) is its owner's, so a
      dashboard message, a channel message, an autonomous wake and a resume
      are the owner's.
    - A turn a guest of its owner opened ([Person_keeper_guest_turn]) is
      judged as an Operator Keeper's: the guest is an unverified channel
      person, and a resume is nobody's.
    - On an Operator Keeper and every walk, a dashboard message is the person the route
      verified as its writer ([dashboard_sender]). Without one it is the
      console's when the installation runs without accounts
      ([accounts_off]) and nobody's otherwise.
      A channel message is the person [chat_writer] names as [Allowed], or an
      unverified one. An autonomous wake and a resume are nobody's.
    - A message from another Keeper carries no principal yet, and an agent
      session's name is unverified: both are nobody's.
    [accounts_off] is asked only for a dashboard message, and [chat_writer]
    is forced only for a channel message. *)

val accounts_off : unit -> bool
(** Whether the installation runs without accounts: the access environment
    is the test operator's, or the zone's mode is [Off] or [Not_bootstrapped].
    A zone that cannot be read is not. *)

(** Who opened the turn. *)
type turn_speaker =
  | Spoke of Keeper_input_speaker.t  (** The speaker of the turn's own message. *)
  | Resumes of Keeper_input_speaker.t
      (** An official-client resume of a turn in the same operation, carrying
          that turn's speaker. *)

val input_speaker : turn_speaker -> Keeper_input_speaker.t
(** Who the turn's own message is from. A resume's message is the host's. *)

val asked_by : turn_speaker -> Keeper_input_speaker.t
(** Who asked for the turn's work. A resume goes on with what the speaker of
    the resumed turn asked. *)

val of_turn :
  walk_owner:Keeper_walk_owner.walk_owner ->
  turn_speaker:turn_speaker ->
  dashboard_sender:Authz_types.User_id.t option ->
  chat_writer:Keeper_chat_writer.t Lazy.t ->
  principal
(** {!speaker} with the zone read for what it asks: the installation runs
    without accounts when the access environment is the test operator's or
    the zone's mode is [Off] or [Not_bootstrapped]; a channel's person is the
    one [chat_writer] names as [Allowed]. A zone that cannot be read gives
    neither.

    A resume works for the principal of the turn it continues, judged again
    when the resumed turn opened ([Resumed]): a link removed in between
    leaves it [Nobody].

    [dashboard_sender] is judged again too: a person the zone no longer
    holds active, or a zone that cannot be read, leaves the message
    without one. *)

val of_question :
  keeper_name:string ->
  walk_owner:Keeper_walk_owner.walk_owner ->
  chat_writer:Keeper_chat_writer.t Lazy.t ->
  principal:principal ->
  read_operation:
    (Keeper_operation_id.t -> (Keeper_chat_operation.t option, string) result) ->
  Keeper_approval_origin.t ->
  principal
(** Whom an approved question was asked for, judged again now. An approval
    wakes an autonomous turn, which on an Operator Keeper works for nobody,
    while the question may have been asked in a person's turn. The approval
    answers that question, so it is compared as a resume of that turn; the
    waking turn itself keeps [principal].

    A question a chat operation asked is that operation's speaker's, read from
    its stored source as {!of_turn} read it when the operation ran: a person
    disabled or unlinked since leaves [Nobody]. Any other question is the
    running turn's [principal]. So is one whose operation is gone or cannot be
    read: where that is [Nobody], a person's approval does not fit and the call
    asks again. *)
