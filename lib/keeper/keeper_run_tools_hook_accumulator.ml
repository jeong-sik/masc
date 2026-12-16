(** Hook accumulator for Agent_core.Agent.run hook callbacks, extracted
    from keeper_run_tools.ml.

    AGENT_CORE hooks (before_turn, on_tool_executed) cannot return values, so
    they write into a single mutable {!hook_accumulator} during
    Agent.run execution. After the run returns, the turn reads its fields
    directly. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile
open Keeper_agent_tool_surface
open Keeper_agent_result

type delivered_source_invalidations =
  { keepers_dir : string
  ; invalidations : Keeper_memory_source_current.delivered_invalidation list
  }

type hook_accumulator =
  { mutable meta : Keeper_meta_contract.keeper_meta
  ; mutable tool_calls : tool_call_detail list
  ; mutable committed_inline_execution_ids_rev : Ids.Execution_id.t list option
  ; mutable current_turn : int
  ; mutable tool_surface : tool_surface_metrics
  ; mutable requested_tool_names : string list
  ; mutable receipt_completion_contract_result :
      Keeper_execution_receipt.completion_contract_result
    (* Last agent-core turn's context assembly, written by the
       before_turn_params hook, read at the receipt/TurnRecord write site
       in run_turn. Last-write-wins matches the turn-context cell
       semantics the receipt already uses. *)
  ; mutable receipt_actionable_signal :
      Keeper_contract_classifier.actionable_signal option
    (* Root B (#22710): world-observation actionable signal computed from the
       turn's [world_observation] in run_turn, carried into the receipt so
       [operator_disposition] can replace the [goal_ids = []] proxy. [None]
       until the contract-status write site sets it. *)
  ; mutable prompt_blocks : Turn_record.prompt_block list
  ; mutable extra_system_context_assembly : Keeper_context_assembly.t option
    (** The renderer-issued proof from the latest assembly. [None] means the
        assembly hook has not produced a value yet. Prefix coverage and empty
        carrier presence are preserved inside the immutable proof. *)
  ; mutable issued_ordinary_digest :
      (string * Keeper_memory_os_recall.ordinary_digest_proof) option
  ; mutable issued_world_recall :
      (string * Keeper_workspace_memory_host_recall.delivered_fact list) option
  ; mutable wire_prompt_tokens : Keeper_agent_result.wire_prompt_tokens option
    (* Sum of the turn's provider responses' wire [cache_n] / [prompt_n],
       written by the after_turn hook. *)
  ; mutable delivered_source_invalidations :
      delivered_source_invalidations option
    (* Source-bound invalidations rendered into the active runtime attempt's
       first-round prompt paired with the exact directory they came from;
       overwritten per attempt and retired strictly after committed receipt
       settlement. *)
  ; mutable meter : Keeper_turn_meter.t
    (* This turn's Agent Core responses and its start, written by the
       response-usage hook and read when a request is assembled. *)
  }

let create ~meta ~tool_surface ~turn_started =
  { meta
  ; tool_calls = []
  ; committed_inline_execution_ids_rev = Some []
  ; current_turn = 0
  ; tool_surface
  ; requested_tool_names = []
  ; receipt_completion_contract_result =
      Keeper_execution_receipt.Completion_observation_unknown
  ; receipt_actionable_signal = None
  ; prompt_blocks = []
  ; extra_system_context_assembly = None
  ; issued_ordinary_digest = None
  ; issued_world_recall = None
  ; wire_prompt_tokens = None
  ; delivered_source_invalidations = None
  ; meter = Keeper_turn_meter.start ~started:turn_started
  }
;;

let clear_delivered_source_invalidations (acc : hook_accumulator) =
  acc.delivered_source_invalidations <- None
;;

let set_delivered_source_invalidations (acc : hook_accumulator) ~keepers_dir invalidations =
  acc.delivered_source_invalidations <-
    match invalidations with
    | [] -> None
    | _ :: _ -> Some { keepers_dir; invalidations }
;;

let extra_system_context_receipt (acc : hook_accumulator) =
  Option.bind acc.extra_system_context_assembly
    (fun assembly -> assembly.Keeper_context_assembly.receipt)
;;

let record_requested_tool_names (acc : hook_accumulator) requested =
  acc.requested_tool_names <- requested
;;

let record_inline_receipt_committed (acc : hook_accumulator) ~keeper_turn_id =
  let keeper_name = acc.meta.name in
  let trace_id = Keeper_id.Trace_id.to_string acc.meta.runtime.trace_id in
  fun ~keeper_name:source_keeper
      ~(turn_context : Keeper_tool_call_log_context.turn_context) execution_id ->
    if String.equal source_keeper keeper_name
       && turn_context.trace_id = Some trace_id
       && turn_context.keeper_turn_id = Some keeper_turn_id
    then
      match acc.committed_inline_execution_ids_rev with
      | None -> ()
      | Some ids -> acc.committed_inline_execution_ids_rev <- Some (execution_id :: ids)
;;

let take_execution_ids (acc : hook_accumulator) ~trajectory_execution_ids =
  let inline_ids =
    match acc.committed_inline_execution_ids_rev with
    | None -> []
    | Some ids ->
      acc.committed_inline_execution_ids_rev <- None;
      List.rev ids
  in
  let seen = Hashtbl.create (List.length trajectory_execution_ids + List.length inline_ids) in
  List.filter
    (fun execution_id ->
       let key = Ids.Execution_id.to_string execution_id in
       if Hashtbl.mem seen key then false
       else (Hashtbl.add seen key (); true))
    (trajectory_execution_ids @ inline_ids)
;;

let record_wire_prompt_tokens
      (acc : hook_accumulator)
      (response : Agent_core.Types.api_response)
  =
  match response.Agent_core.Types.telemetry with
  | Some
      { Agent_core.Types.timings =
          Some { Agent_core.Types.cache_n = Some cache_n; prompt_n = Some prompt_n; _ }
      ; _
      } ->
    acc.wire_prompt_tokens
    <- Some
         (match acc.wire_prompt_tokens with
          | None -> { Keeper_agent_result.cache_n; prompt_n }
          | Some sum ->
            { Keeper_agent_result.cache_n = sum.cache_n + cache_n
            ; prompt_n = sum.prompt_n + prompt_n
            })
  | Some { timings = Some _; _ } | Some { timings = None; _ } | None -> ()
;;

let record_meter_response (acc : hook_accumulator) ~model sample =
  acc.meter <- Keeper_turn_meter.observe acc.meter ~model sample
;;
