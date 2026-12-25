(** producer-typed turn outcome.

    A turn's answer ({!Keeper_request_outcome.answer}) says beside its words whether
    they are model output ([Visible_reply]), absent from the
    visible surface ([No_visible_reply]), a continuation boundary
    ([Continuation_checkpoint]), a stalled operation that saved nothing and
    goes back to the queue to run again from its input ([Input_restart]),
    a completed terminal external delivery ([Terminal_effect_settled]), or a
    stop for an approval ([Awaiting_gate_approval]).
    Consumers (lane persistence, stream terminal, direct-reply surface,
    dashboard) match on the decoded variant; control state is never
    synthesized into assistant prose.

    [Input_restart] says nothing to the person who asked. No progress was
    kept, so a status that the work was saved would be untrue, and one such
    status per attempt piles up under the same message. The answer, or the
    operation's failure once its restarts run out, is what reaches them.

    [Awaiting_gate_approval] is the end of a run whose request waits for an
    approval. A tool call that needs one is parked and the run goes on, so the
    Keeper has often told the person what it waits for by the time the run
    ends. The answer has those words, or [""] when it said nothing. They are not
    the answer of the request: the run that resumes with the decision writes
    that. {!Keeper_direct_turn_end} produces it when it suspends the request.

    [Handed_to_next_turn] is the end of a request whose approval was decided
    but whose own conversation cannot go on, for example because another turn
    ran in it meanwhile. The decision stays with the Keeper, and its next turn
    acts on it and answers. The request has no words, no files and no failure.
    {!Keeper_request_outcome.handed_over} produces it. *)

(** Re-export the same closed set as the extracted connector plan. *)
type t = Connector_laws.turn_outcome =
  | Visible_reply
  | Continuation_checkpoint
  | Input_restart
  | Terminal_effect_settled
  | Awaiting_gate_approval
  | Handed_to_next_turn
  | No_visible_reply

val equal : t -> t -> bool

val to_label : t -> string
(** Closed wire labels: ["visible_reply"] / ["continuation_checkpoint"] /
    ["input_restart"] / ["external_effect_completed"] / ["external_effect_pending"] /
    ["handed_to_next_turn"] / ["no_visible_reply"].

    Two constructors were renamed to what their outcome is while their
    labels stayed where readers already look — the dashboard decoder, the
    cross-language parity test that reads these strings out of this file,
    and the chat lanes that hold them on disk.
    [Terminal_effect_settled] keeps ["external_effect_completed"]: a
    terminal tool finished delivering the reply, which has nothing to do
    with the Gate. [Awaiting_gate_approval] keeps
    ["external_effect_pending"]: what the turn was waiting for was an
    operator's answer at the Gate. *)

val of_label : string -> t option
(** Inverse of {!to_label}; [None] on any other string. *)

val answer_comes_later : t -> bool
(** The turn is over, and a later turn answers the person. *)

val of_result_surface : response_text:string -> Runtime_agent.stop_reason -> t
(** Classify the reply-surface contract for a completed keeper run.
    [Completed] with blank [response_text] is [No_visible_reply], not
    [Visible_reply].  This keeps hidden read-only/tool-only runtime turns
    from being reported as user-visible replies while preserving the
    explicit continuation checkpoint outcome for control-yield stops.
    No stop reason maps to [Awaiting_gate_approval] or [Handed_to_next_turn]:
    a run ends without knowing whether its request waits or can go on, and
    {!Keeper_direct_turn_end} decides that. A
    runtime execution-limit observation does not create a MASC lifecycle
    gate. *)
