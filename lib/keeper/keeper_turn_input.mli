(** What a turn gives its model: the history it goes on from, the message it
    answers, and the evidence of the approvals and Asks that were answered. *)

type t =
  { context : Keeper_types.working_context
  ; history : Keeper_turn_history.t  (** How the turn's checkpoints are saved. *)
  ; messages : Agent_core.Types.message list
  ; demotion_seed : Agent_core.Types.message list
      (** The history before this turn could add to it. It is bound to
          [messages] by position. *)
  ; checkpoint : Agent_core.Checkpoint.t option
  ; user_message : string
  ; speaker : Keeper_input_speaker.t
      (** Who wrote [user_message], as its stored copies say. *)
  ; user_blocks : Agent_core.Types.content_block list option
      (** The structured form of [user_message], when the request had one. *)
  ; already_in_history : bool
      (** Whether [checkpoint] already ends with this turn's input. An Agent
          Core run then goes on without appending [user_message]. An official
          client's session still needs it: its resume API does not import this
          history. *)
  }

val admit_answers :
  resume:Keeper_turn_resume.t ->
  answers:Keeper_gate_replay.model_message ->
  answered_asks:Keeper_unified_prompt.answered_ask_turn_input list ->
  metadata:(Keeper_input_speaker.t -> Agent_core.Types.metadata) ->
  keeper_name:string ->
  session:Keeper_types.session_context ->
  ?on_evidence_admitted:(Agent_core.Checkpoint.t -> (unit, string) result) ->
  t ->
  (t, string) result
(** Put [answers], and the Asks answered with them, into the turn's input.

    A person's message that gets the outcome of an approval after it is the
    host's text from then on, and names the person as the one who asked
    ({!Keeper_input_speaker.Request_sent_again}). The stored prefix is bound
    to the original input before the host adds anything. Without answers the
    message stays theirs, and so does the text of a paste that the host puts
    after it when the file could not be delivered. [metadata] makes what a
    stored copy carries from who wrote it.

    Approval evidence is saved into the history before the model is asked
    ({!Keeper_approval_input_checkpoint.admit}), and the turn goes on from what
    was saved. A request with blocks of its own keeps them as its input
    instead, unless the turn resumes a decided approval; blocks may carry media
    or instructions the evidence does not name. An official client is given
    the answers in its own session.

    [on_evidence_admitted] is called with the checkpoint the turn goes on
    from. [Error] is evidence that could not be saved, or a refusal of that
    callback; nothing may be dispatched then. *)
