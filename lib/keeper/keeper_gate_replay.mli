(** An approval owns its effect.

    A Gate approval authorizes one exact operation identity and canonical
    complete input. Before this module, the only way that authorization
    could be spent was for the Keeper model to re-emit a byte-identical
    tool call; a non-deterministic producer cannot do that for large write
    payloads, so approved writes were never applied (#25947).

    The durable delivery entry already stores the approved input, so the
    runtime replays that stored payload directly. At execution, the producer
    re-derives its canonical input and applies its ordinary Gate exact-match
    semantics. Only resource identities that the producer includes are pinned:
    filesystem atomic replace pins the root and parent capabilities, append
    additionally pins the existing target, and patch additionally pins its
    source. Atomic replace authorizes replacing the named directory entry and
    does not pin the prior target inode.

    What one visit does with an approval is {!Approved_effect_laws.visit}:
    make the call, tell or write the result of one that was made, or say why
    none can be made. One visit settles an approval of the host's own call
    whenever the stores answer, so the turn after it does not meet it again. *)

type replay_journal =
  | Replay_journal_recorded
  | Replay_journal_already_recorded

type repair_stage =
  | Resolution_lookup
  | Evidence_storage
  | Replay_journal
  | Stale_grant_retirement
  | Invalid_resolution_state

type outcome =
  | Not_applicable  (** The Keeper's own turn makes the approved call. *)
  | Applied of
      { operation : string
      ; output_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
  | Applied_with_warning of
      { operation : string
      ; detail_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
  | Failed of
      { operation : string
      ; detail_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
      (** The call did not start, and the approval is spent. The same call asks
          for a new approval. *)
  | Indeterminate of
      { operation : string
      ; detail_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
      (** The effect may already have happened. This is a durable terminal
          outcome and is never eligible for replay. *)
  | Repair_required of
      { operation : string
      ; stage : repair_stage
      ; detail : string
      }
      (** A store did not answer or did not take a write. The turn stops here
          and its wake stays. A result that this process still holds is
          written by a later attempt, and nothing runs again. *)
  | Resolution_absent of
      { absence : Keeper_approval_queue_result.resolution_absence }
      (** The durable store has no resolution behind the queued approval
          ({!Keeper_approval_queue_result.resolution_absence}): nothing can be
          replayed and reading again cannot change that. The turn proceeds
          with this told to the model once; the queue entry is retired at
          intake, so no wake stays behind it. *)

val outcome_to_string : outcome -> string
(** Render operation, journal state, exact evidence byte count, and SHA-256
    only. Full replay output is never copied into operational logs. *)

type replay_execution =
  { outcome : outcome
  ; terminal_effect_receipt :
      Keeper_tool_execution.terminal_effect_receipt option
  }
(** The outcome and its producer-owned turn-settlement receipt stay together.
    Only a successfully applied connector post carries a terminal receipt. *)

type model_evidence

type model_message = private
  { text : string
  ; resolution_blocks : Agent_core.Types.content_block list
      (** The fragments [text] appends after the original user input, plus
          exact public artifact markers that retain replay payloads. A structured input already holds
          the original, so it appends these blocks instead of [text]. *)
  ; resolutions : Keeper_event_queue.hitl_resolution list
      (** Every observed resolution, including repair/absence states that
          produce neither canonical evidence nor an exact-call instruction. *)
  ; replay_evidence : model_evidence list
  ; instruction_resolutions : Keeper_event_queue.hitl_resolution list
  ; approval_input_bindings :
      (Keeper_chat_delivery_identity.approval_input_binding list, string) result
      (** Prepared canonical input identities, in source order. Replay inputs
          exclude execution/recovery journal disposition; singleton notices
          identify their own rendered fragment without the base user cue.
          These are neither admission witnesses nor provider wire-byte hashes.
          Failure drops optional tool projection and never grants replay/ACK. *)
  }
(** Each resolution keeps its own evidence identity. The text contains the
    original user input once; a list grants neither replay nor queue ACK
    authority. Canonical admission and provider projection must preserve every
    evidence item in this order. *)

type resolution_input

type resolution_input_error =
  | Replay_approval_mismatch of { resolution_id : string; replay_id : string }
  | Replay_for_rejected_resolution of string

val resolution_input_error_to_string : resolution_input_error -> string

val resolution_input :
  resolution:Keeper_event_queue.hitl_resolution ->
  replay_delivery:(string * replay_execution) option ->
  (resolution_input, resolution_input_error) result
(** Bind one observed resolution to its own host replay outcome. A replay
    for a different approval or a rejected resolution is refused; two lists
    cannot be joined by their positions. No grant is created or consumed. *)

val input_resolution : resolution_input -> Keeper_event_queue.hitl_resolution
val input_replay_execution : resolution_input -> replay_execution option
(** Read-only projections of one bound input; its source, outcome and terminal
    receipt cannot be assigned to another approval by parallel list position. *)

val append_model_evidence :
  approval_id:string -> user_message:string -> outcome -> model_message
(** Append a typed artifact reference to canonical model state. The exact
    payload is deliberately absent from [text] and is available only through
    [replay_evidence]. *)

val append_model_evidence_block :
  model_evidence ->
  Agent_core.Types.content_block list ->
  Agent_core.Types.content_block list
(** Append the same canonical replay reference to a structured user input.
    This keeps replay evidence live when a multimodal goal uses [goal_blocks]
    instead of the string [goal]. A separate exact marker owns the public
    artifact and its manifest children after the approval sidecar retires. *)

(** Stable canonical input and identity from the durable result. Replay
    journal disposition is deliberately excluded: recovery is the same input. *)
val approval_input : model_evidence ->
  (Keeper_approval_input_admission.identity * Agent_core.Types.message,
   Keeper_approval_input_admission.error) result

val project_model_input :
  base_path:string ->
  model_evidence ->
  Agent_core.Types.message list ->
  (Agent_core.Types.message list, Agent_core.Error.t) result
(** Append the canonical typed artifact reference as an explicit provider-only
    message. Exact replay bytes remain in durable storage and are read through
    [keeper_artifact_read], so replay evidence cannot bypass provider-input
    windowing. *)

val project_model_inputs :
  base_path:string ->
  model_evidence list ->
  Agent_core.Types.message list ->
  (Agent_core.Types.message list, Agent_core.Error.t) result
(** Restore ordered evidence in a provider-only view. Intact surviving inputs
    anchor missing predecessors immediately before them; missing successors
    are appended after the retained view. Existing messages remain in place.
    Duplicate or reversed surviving evidence is refused rather than silently
    changing the causal order. Canonical history is never rewritten. *)

val approved_resolution_message :
  approval_id:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  user_message:string ->
  string
(** Render an unspent approval. For a call that the host makes, the model is
    told that its result is missing. For a call that the Keeper makes, it gets
    the exact input and hears that the approval ends with this turn, unless a
    later one names it. A turn that ends before the call can leave the approval
    to the next one ([Approved_effect_laws.keeps_unused]), which is told
    again. *)

val user_message_with_hitl_resolution :
  base_path:string ->
  user_message:string ->
  Keeper_event_queue.hitl_resolution option ->
  model_message
(** Render a durable HITL resolution that was not freshly replayed in this
    setup. Consumed approvals keep the typed content-addressed reference in
    canonical state. *)

val compose_model_message :
  base_path:string ->
  user_message:string ->
  inputs:resolution_input list ->
  model_message
(** Build the model message once, after host replay, in input order. Every
    input appends only its own current instruction or result to the accumulated
    text. A fresh replay never retains its pre-replay exact approval payload.
    Canonical history/checkpoints keep each independent artifact reference. *)

(** Make the call behind [approval_id], at most once.

    Covers the operations of {!Keeper_gate.replayable}. Any other operation is
    {!Not_applicable}: the turn makes the call itself.

    [gate_context] is the same causal-context provider the model-issued write
    path supplies. When the producer re-derives an input that is not the
    approved one, the approval is spent and the changed call follows the
    producer's ordinary Gate; replay adds no second authorization constraint.
    A call that needs no decision any more starts once the approval is spent
    ({!Keeper_gate.start_exempt}).
    A stored input that this build cannot read back starts nothing and settles
    as {!Failed}.
    [release_post] is the turn's too: an approved text that lands in the
    conversation of [continuation_channel] still passes its answer cable, and
    one the cable holds settles as {!Failed} with nothing sent. The cable is
    asked before the approval is consumed: a review that a stop or a restart
    ends leaves the approval, and the next wake asks again.

    The caller already runs in the Keeper Owner child.
    Replay does not add an approval claim or workspace-wide backpressure Gate.
    Consumption is the durable one-shot grant. A repeated call after a
    successful replay returns the durable outcome without invoking the effect.
    An approval that is spent without a result names a call that may have
    begun: it settles as the reply that a media reading kept, or as
    {!Indeterminate}. The effect is never run again and the wake can advance.

    A producer that gives no execution, or that cannot say whether its call
    began, settles the approval as well. When the approval was still unspent at
    its end the call did not start, so it is {!Failed}
    ({!Approved_effect_laws.known}), and otherwise it is looked back on as
    above.

    A [tool_execute] that asked for [run_in_background] starts in the
    background, as the model-issued call does
    ({!Keeper_execute_background.defer}). Its approval is consumed first
    ({!Keeper_gate.carry_committed_cycle_grant}) and the worker's Gate
    decision takes that consumption, so no second approval is asked. The
    outcome is {!Applied} with the start record as its output; the command's
    end arrives as a tool-result receipt. An approval that cannot be consumed
    first starts nothing and settles as {!Failed} (or a stale-grant repair). A
    start the background owner refuses is {!Failed}; one whose acceptance is
    unknown is {!Indeterminate}. *)
val replay_approved_effect :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  publication_recovery:Keeper_publication_recovery_availability.turn_context ->
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  release_post:Keeper_chat_writer.release_post ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  grant:Keeper_gate.cycle_grant ->
  approval_id:string ->
  unit ->
  outcome

val replay_approved_effect_with_receipt :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  publication_recovery:Keeper_publication_recovery_availability.turn_context ->
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  release_post:Keeper_chat_writer.release_post ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?identity_transports:Keeper_identity_tools.transports ->
  grant:Keeper_gate.cycle_grant ->
  approval_id:string ->
  unit ->
  replay_execution
(** Replay exactly once and retain the typed connector-post receipt needed by
    turn finalization. [replay_approved_effect] is the outcome-only projection
    for callers that do not own a turn boundary. Identity replay retains its
    received artifacts in the private replay-results owner alongside the
    model-facing evidence reference. Persistence repair keeps those roots
    without repeating the remote effect. A producer's typed public artifact
    is reused directly, preserving its manifest ownership of child media.
    [identity_transports], when supplied,
    replaces only the identity producer's transport dependencies. *)

val replay_resolution_inputs :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  publication_recovery:Keeper_publication_recovery_availability.turn_context ->
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  release_post:Keeper_chat_writer.release_post ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  Keeper_hitl_resolution_batch.t ->
  resolution_input list
(** Serial host replay in frozen source order. A background [tool_execute]
    is only started here, so later approvals do not wait for it to end. Each
    approval spends only its own grant and uses its own captured continuation
    channel. A repair stops
    before later effects, returning the completed prefix and repair input;
    the caller must refuse provider dispatch and retain all wakes. The same
    turn's runtime fallback recovers this vector rather than selecting anew.
    A multiple cohort cannot fall back to a representative provider grant or
    acquire a terminal connector receipt. Cancellation propagates unchanged. *)

module For_testing : sig
  val replay_media_with_receipt :
    media_replayer:(grant:Keeper_gate.cycle_grant -> approval_id:string -> input:Yojson.Safe.t ->
      (Keeper_tool_execution.t, Keeper_media_reading_producer.error) result) ->
    config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
    publication_recovery:Keeper_publication_recovery_availability.turn_context ->
    turn_sandbox_factory:Keeper_sandbox_factory.t option ->
    grant:Keeper_gate.cycle_grant -> approval_id:string -> unit -> replay_execution
  (** The same replay path with an explicit media invocation port for this
      call only. Actual queue lookup, consumed recovery and Gate result
      persistence still run; no process-global override is installed. *)

  val persist_replay_artifact :
    base_path:string ->
    string ->
    (Tool_output.artifact_ref, string) result

  val settle_pre_effect_failure :
    base_path:string ->
    approval_id:string ->
    detail:string ->
    (replay_execution, string) result

  val with_replay_evidence_persister :
    ( base_path:string
      -> string
      -> (Tool_output.artifact_ref, string) result ) ->
    (unit -> 'a) ->
    'a
end
