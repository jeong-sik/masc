(** The turns whose text comes back to a Keeper in a later one.

    A turn takes up what waited for its Keeper, and the Keeper's own model
    wrote some of it in a turn that has ended: a schedule's message, a
    question, what a fork was given, a request it sent to itself. The model
    wrote it after it read its
    conversation. When that conversation is over, the text can hold what
    others wrote in it, so the session record is told which turn it was and
    decides whose names come along ({!Keeper_session_record.enter_turn}).

    [None] stands for a turn nobody noted. After a clear it counts as one of
    an earlier conversation. *)

val of_speaker :
  keeper_name:string -> Keeper_input_speaker.t -> Ids.Turn_ref.t option list
(** The turn of [keeper_name] that wrote a request this speaker sent. [None]
    when the Keeper sent it to itself: the request can wait while its history is
    cleared, and it notes no turn. Empty for every other speaker, whose own
    record a message does not carry (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.5). *)

val of_owed_lines :
  keeper_name:string ->
  Keeper_world_observation_message_scope.pending_message list ->
  Ids.Turn_ref.t option list
(** The same for the chat lines the Keeper owes an answer: [None] for each one
    it sent to itself. *)

val of_schedule :
  keeper_name:string -> Schedule_domain.schedule_request -> Ids.Turn_ref.t option list
(** The turn of [keeper_name] that wrote the message this schedule holds.
    Empty when somebody else wrote it. [None] when the schedule does not know
    in which turn [keeper_name] wrote it
    ({!Schedule_domain.schedule_request.written_in}), or notes nobody and
    [keeper_name] asked for it. *)

val of_events :
  config:Workspace.config ->
  keeper_name:string ->
  Keeper_world_observation.pending_board_event list ->
  Ids.Turn_ref.t option list
(** The turns whose text these rows bring to the turn that takes them up: the
    one that started a fork, asked an answered question, or wrote the message
    of a due schedule, also of one a patchbay cable carried here. A finished
    delegation notes no turn, so it gives [None].

    A due schedule's row names the schedule, and the ledger says who wrote it.
    When the ledger does not read, or the schedule was edited or removed since
    it woke the Keeper, nobody can say which turn wrote this message, and the
    row gives [None]. *)
