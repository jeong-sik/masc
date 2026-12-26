(** Private typed ownership chain for one Agent execution journal.
    Construction requires an owned writer and never discovers paths or product
    policy. Abstract descendants cannot be moved across another scope. *)

type t
type turn
type provider_attempt
type scope_locator
type invocation_locator
type invocation

type invocation_authority = private
  { invocation : Tool_contract.Invocation.t
  ; tool_name : string
  ; input : Yojson.Safe.t
  }

type settled_invocation = private
  { authority : invocation_authority
  ; result : Llm_provider.Types.content_block
  }

type tool_result = private
  { invocation : Tool_contract.Invocation.t
  ; tool_name : string
  ; input : Yojson.Safe.t
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; outcome : Llm_provider.Types.tool_result_outcome
  }

type execution =
  | Executed of tool_result * Execution_journal.cursor * int
  | Replayed of tool_result

type invocation_progress =
  | Invocation_unattempted
  | Invocation_attempted_or_settled

type abort_reason =
  | Failed of Execution_event.failure
  | Cancelled of
      { reason : string option
      ; data : Yojson.Safe.t option
      }

type operator_repair_reason = Effect_outcome_unknown

type recovery_action =
  | Retire
  | Operator_repair_required of operator_repair_reason

type error =
  | Admission_failed of Execution_lane_writer.submit_error
  | Mutation_failed of Execution_lane_writer.ticket_error
  | Invalid_provider_attempt of string
  | Scope_unavailable of Execution_lane_writer.read_error
  | Run_not_found
  | Agent_identity_mismatch of
      { expected : string
      ; actual : string
      }
  | Invocation_locator_mismatch
  | Resume_topology_mismatch of string
  | Invalid_tool_result
  | Bus_observation_failed of Execution_bus_observation.error
  | Settlement_failed of Execution_tool_settlement.error

val error_to_string : error -> string

type recovery_evidence =
  { recovery : recovery_action
  ; has_tool_attempts : bool
  ; settled_tool_results : Llm_provider.Types.content_block list
  ; complete : bool
        (** The newest turn ended the run: its response called no Tool, or its
            Tool ends the run and succeeded. A run that stopped at a Tool
            boundary for its host is not complete. *)
  }

val recovery_evidence_from_tree :
  read_node:(Execution_event.Node_id.t -> (Execution_journal.node_view, 'error) result) ->
  root:Execution_event.Node_id.t -> (recovery_evidence, 'error) result
(** The settled results belong to this root Agent run. Recursive child results
    stay behind their enclosing root invocation's own result. [read_node]
    supplies one authoritative journal view; an admitted invocation with
    children but no result requires repair. *)

val start : writer:Execution_lane_writer.t -> agent_name:string -> (t, error) result
val scope_locator : t -> scope_locator
val bind_input : scope_locator -> index:int -> Types.message -> scope_locator
val verify_input :
  scope_locator -> first_message:int -> messages:Types.message list ->
  supplied:Types.content_block list option -> (unit, Error.t) result

val scope_locator_run_id : scope_locator -> Execution_event.Run_id.t
val scope_locator_to_yojson : scope_locator -> Yojson.Safe.t
val scope_locator_of_yojson : Yojson.Safe.t -> (scope_locator, string) result

val resume
  :  writer:Execution_lane_writer.t
  -> agent_name:string
  -> scope_locator
  -> (t, error) result

(** Resume only a still-running root for public Agent execution. Terminal roots
    remain readable through {!resume} for audit/replay inspection. *)
val resume_running
  :  writer:Execution_lane_writer.t
  -> agent_name:string
  -> scope_locator
  -> (t, error) result

(** A run found again by its locator. [Succeeded_root] is a run whose last
    process closed it and may not have handed its result to the host. Nothing
    can be written to it. *)
type resumed_root =
  | Running_root of t
  | Succeeded_root of t

(** Like {!resume_running}, and also finds a run that ended [Succeeded]. A run
    that failed or was cancelled is refused. *)
val resume_root
  :  writer:Execution_lane_writer.t
  -> agent_name:string
  -> scope_locator
  -> (resumed_root, error) result

(** Record the host's claim that the process which last wrote this resumed run
    has exited, so no code it started is still running. On such a scope,
    {!execute_phased} without [asked_again] meets an open attempt of an open invocation of a Tool
    that continues the turn ([Continue_after_success]) and settles it instead
    of failing: the attempt and the child runs under it close [Cancelled], and
    the invocation gets a failed ToolResult of kind
    [Writer_exited_tool_error]. The handler does not run. A descendant Tool
    invocation with an attempt but no result fails closed even if a child
    abort already closed it. Recorded descendant results remain valid.
    Without the claim, and for a Tool that ends the run, the attempt fails
    closed as before. *)
val after_writer_exit : t -> t

(** Total classification of a turn node found at a resume ordinal. [Settled] is a
    turn already [Closed Succeeded] under a still-[Running] root: an idempotent
    completed boundary (crash after {!close_turn} but before the root
    {!finish}). A [Closed Failed]/[Closed Cancelled] turn stays a
    [Resume_topology_mismatch] error (fail-closed on real corruption). *)
type turn_resume =
  | Resume_turn_absent
  | Resume_turn_open of turn
  | Resume_turn_settled of turn

(** Total classification of a provider attempt found under a resumed turn.
    [Settled] is a provider attempt already [Closed Succeeded] under a still-open
    turn (crash inside [close_success] after the provider close but before the
    turn close). See {!turn_resume} for the fail-closed contract. *)
type provider_resume =
  | Resume_provider_absent
  | Resume_provider_open of provider_attempt
  | Resume_provider_settled of provider_attempt

val open_turn : t -> ordinal:int -> (turn, error) result
val resume_turn : t -> ordinal:int -> (turn_resume, error) result

(** Classify the current turn from durable topology, without a caller-supplied
    ordinal. This is a recovery-only lookup; the turn identity is owned by the
    journal, never reconstructed from mutable agent state. [Resume_turn_open] is
    the single still-open turn (resume it); [Resume_turn_settled] is the
    highest-ordinal turn already [Closed Succeeded] under a still-[Running] root
    (an idempotent completed boundary to replay, not re-run); a [Closed
    Failed]/[Cancelled] frontier stays a [Resume_topology_mismatch] error;
    [Resume_turn_absent] is a genuinely fresh resume. *)
val resume_current_turn : t -> (turn_resume, error) result

val turn_ordinal : turn -> int

(** Whether both scopes use the exact same live writer authority. Separate
    journal opens do not share a live observer or acknowledgement cursor. *)
val shares_writer : t -> t -> bool

(** Record the exact prepared tool names before dispatch. Repeating the same
    preparation at a provider-free resume frontier is idempotent; a changed
    preparation is rejected. *)
val record_turn_ready : turn -> tool_names:string list -> (unit, error) result

(** Materialize the exact binding selected for provider dispatch. *)
val open_provider_attempt
  :  turn
  -> ordinal:int
  -> Binding_identity.t
  -> (provider_attempt, error) result

(** Resolve the last attempt. Earlier attempts must be consecutive, closed
    as failed before the next attempt opens, and have no collected response
    or children. A closed failure at the frontier stays a recovery error. *)
val resume_provider_attempt : turn -> (provider_resume, error) result

val turn_unanswered : turn -> (bool, error) result
(** No provider attempt of the turn closed as succeeded or has a Tool
    invocation. A turn without an attempt is unanswered too. *)

(** Persist the returned request fact once on its exact provider attempt,
    independently of whether a response or an error was returned. *)
val record_provider_request_provenance
  :  provider_attempt
  -> Llm_provider.Completion_outcome.request_provenance
  -> (unit, error) result

(** Materialize the exact admitted provider response and its tool admission
    once on its owning attempt. *)
val record_provider_response
  :  provider_attempt
  -> Execution_provider_response_snapshot.t
  -> (unit, error) result

(** Read the exact response and admission authority required for restart
    recovery. *)
val provider_response
  :  provider_attempt
  -> (Execution_provider_response_snapshot.t, error) result

(** Atomically open an invocation and materialize the exact ToolUse input. *)
val open_invocation
  :  provider_attempt
  -> invocation:Tool_contract.Invocation.t
  -> tool_name:string
  -> input:Yojson.Safe.t
  -> (invocation, error) result

val find_invocation
  :  provider_attempt
  -> invocation:Tool_contract.Invocation.t
  -> tool_name:string
  -> input:Yojson.Safe.t
  -> (invocation option, error) result

(** Classify whether a durable invocation has crossed the effect-attempt
    boundary. An unattempted invocation carries no approval authority by
    itself: callers upgrading from an older admission protocol must run the
    current gate again before execution. *)
val invocation_progress : invocation -> (invocation_progress, error) result

(** Persist a model-visible blocked result without opening an effect attempt.
    Only an open invocation classified as [Invocation_unattempted] is accepted. *)
val settle_unattempted_invocation
  :  invocation
  -> content:string
  -> outcome:Llm_provider.Types.tool_result_outcome
  -> (unit, error) result

(** Whether every opened invocation has a durable result. A call of the
    response that was never opened is not seen, so [true] does not say that
    the batch is finished. Without any invocation the answer is [true]: a
    refused terminal mix returns its results and opens none. *)
val provider_invocations_settled : provider_attempt -> (bool, error) result

(** Exact immutable invocation authority reconstructed only from persisted
    Tool_invocation nodes and their materialized ToolUse input. Results are
    ordered by planned index. *)
val provider_invocations : provider_attempt -> (invocation_authority list, error) result

(** Compare a restored ToolUse occurrence to exact persisted authority. This
    validates id, order, turn, name, input, schedule, and completion without
    consulting the current tool catalog. *)
val validate_invocation_authority
  :  invocation_authority
  -> turn:int
  -> planned_index:int
  -> tool_use_id:string
  -> tool_name:string
  -> input:Yojson.Safe.t
  -> (unit, error) result

(** Exact settled invocation/result pairs reconstructed from the journal and
    ordered by immutable planned index. An invocation without a durable result
    is left out. Compare the pairs with the calls of the response to know
    whether the batch is finished. *)
val provider_settled_invocations
  :  provider_attempt
  -> (settled_invocation list, error) result

(** Stable opaque coordinates for rebinding after the writer is reopened.
    The locator contains no copied Tool name, input, turn, or schedule; those
    values are reconstructed from the journal's exact durable topology. *)
val bound_invocation : invocation -> Tool_contract.Invocation.t
val invocation_locator : invocation -> invocation_locator

val invocation_locator_to_yojson : invocation_locator -> Yojson.Safe.t
val invocation_locator_of_yojson : Yojson.Safe.t -> (invocation_locator, string) result
val rebind_invocation : t -> invocation_locator -> (invocation, error) result

(** Commit the attempt before the effect and atomically settle its result. *)
val execute
  :  invocation
  -> invoke:
       (start_child:(agent_name:string -> (t, error) result)
        -> tool_name:string
        -> input:Yojson.Safe.t
        -> string * Llm_provider.Types.tool_result_outcome)
  -> (execution, error) result

(** As {!execute}, but the effect returns a callback that runs only after its
    ToolResult is durably settled. Replayed results run neither phase.
    [asked_again] says that the effect is performed once per invocation however
    often it is asked for, so after {!after_writer_exit} an attempt that never
    returned is invoked again. *)
val execute_phased
  :  invocation
  -> asked_again:bool
  -> invoke:
       (start_child:(agent_name:string -> (t, error) result)
        -> tool_name:string
        -> input:Yojson.Safe.t
        -> (string * Llm_provider.Types.content_block list option * Llm_provider.Types.tool_result_outcome) * (unit -> unit))
  -> (execution, error) result

val close_provider_attempt
  :  provider_attempt
  -> Execution_event.terminal
  -> (unit, error) result

val close_turn : turn -> Execution_event.terminal -> (unit, error) result
val finish : t -> Execution_event.terminal -> (unit, error) result

(** Atomically terminate every open descendant and the run root. *)
val abort : t -> abort_reason -> (unit, error) result

(** Classify the terminal scope from its exact durable topology. An invocation
    with an admitted attempt and no settled ToolResult cannot be retried
    automatically because its external effect may already have happened. *)
val terminal_recovery_action : t -> (recovery_action, error) result

(** The same classification with the evidence it was read from, as
    {!recovery_evidence_from_tree} derives it for this scope's root. *)
val terminal_recovery_evidence : t -> (recovery_evidence, error) result

(** Read-only committed Tool attempt/result observations, across the complete
    recursive journal. Each observation includes its exact source cursor. *)
type bus_observation =
  { run_id : Execution_event.Run_id.t
  ; event : Event_bus.event
  ; through : Execution_journal.cursor
  }
type bus_observation_page =
  { observations : bus_observation list
  ; next_cursor : Execution_journal.cursor
  ; high_watermark : Execution_journal.cursor
  ; has_more : bool
  }
val bus_observation_cursor : t -> (Execution_journal.cursor, error) result
val read_bus_observations :
  t -> after:Execution_journal.cursor -> limit:int ->
  (bus_observation_page, error) result

(** Commit an immutable checkpoint on this exact open Agent root. A returned
    success is durable acceptance, before any optional projection sink. *)
val record_checkpoint : t -> Checkpoint_snapshot.t -> (unit, error) result
