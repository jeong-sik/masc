(** MASC Agent Core

    A type-safe, Eio-based single-agent execution engine embedded in MASC.

    This is the top-level module that re-exports all sub-modules
    in dependency-safe order.

    @stability Evolving
    @since 0.93.1 *)

(** {1 Core Modules} *)


(** Wrapped namespaces for the underlying libraries. *)
module Base = Agent_core_base

module Llm_provider = Llm_provider
module Offload = Agent_core_base.Offload
module Types = Agent_core_base.Types
module History = Agent_core_base.History
module Util = Agent_core_base.Util
module Fs_result = Fs_result
module Context = Agent_core_base.Context
module Exact_output = Llm_provider.Exact_output
module Binding_identity = Binding_identity
module Provider_failure_attribution = Provider_failure_attribution
module Retry = Llm_provider.Retry
module Error = Agent_core_base.Error
module Agent_input_request = Agent_core_base.Agent_input_request
module Hooks = Agent_core_base.Hooks
module Tracing = Tracing
module Tool_contract = Agent_core_base.Tool_contract
module Execution_json = Execution_json
(* Expose the codec signature, not an alias requiring its private CMI. *)
module Execution_tool_schedule : module type of Execution_tool_schedule
module Tool = Agent_core_base.Tool
module Mcp = Mcp
module Telemetry_event = Llm_provider.Telemetry_event
module Response_shape = Llm_provider.Response_shape
module Tool_set = Tool_set
module Log = Log
module Caller_scope = Caller_scope
module Event_envelope = Event_envelope

(** The storage inventory reads event payloads for retention, even when
    a stored execution can no longer be resumed by this runtime. *)
module Execution_journal_inventory : sig
  val wal_name : string
  val authority_name : string

  (** Fold over the stored JSON of each event inside the checked commit
      boundary. No filesystem access, scheduler, writer claim or replay.
      The callback must only accumulate a provisional result. Discard it
      on error, including an invalid batch footer after the final event. *)
  val fold
    :  authority:string
    -> wal:string
    -> init:'a
    -> f:('a -> seq:int -> Yojson.Safe.t -> 'a)
    -> ('a, string) result
end

module Event_bus = Event_bus
module Telemetry_bus = Telemetry_bus
module Skill_document = Skill_document
module Structured = Structured
module Checkpoint = Checkpoint
module Checkpoint_snapshot = Checkpoint_snapshot
module Checkpoint_objects = Checkpoint_objects
module Raw_trace = Raw_trace
module Raw_trace_query = Raw_trace_query

module Agent_types = Agent_types
module Agent_lifecycle = Agent_lifecycle
module Agent_lifecycle_events = Agent_lifecycle_events
module Agent_turn = Agent_turn
module Agent_tools = Agent_tools

(** How one [pre_tool_use] decision settles into run / block / reject.

    Exposed because a host that runs tools outside {!Agent_tools} -- a provider
    with its own tool loop -- has to reach the same verdict for the same
    decision. Deciding it twice is how the same hook came to mean different
    things depending on which runtime a caller was bound to. *)
module Agent_tool_pre_execution_gate : sig
  type settlement =
    | Admit
    | Block of string
    | Reject of
        { stage : Hooks.hook_stage
        ; detail : string
        }

  (** The host-facing settlement contract. Internal scheduling and durable
      execution helpers remain private to Agent Core. *)
  val settle
    :  ?tool_approval:Hooks.tool_approval_callback
    -> ?correlation_id:string
    -> ?run_id:string
    -> event_bus:Event_bus.t option
    -> agent_name:string
    -> invocation:Tool_contract.Invocation.t
    -> tool_name:string
    -> input:Yojson.Safe.t
    -> Hooks.hook_decision
    -> settlement
end
module Agent_checkpoint = Agent_checkpoint
module Terminal_tool_receipt = Terminal_tool_receipt
module Agent = Agent
module Tool_guidance_text = Tool_guidance_text
module Trajectory = Trajectory
module Async_agent = Async_agent
module Tool_input_validation = Tool_input_validation
