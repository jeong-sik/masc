(** Hook accumulator for Agent_core.Agent.run hook callbacks.

    AGENT_CORE hooks (before_turn, on_tool_executed) cannot return values, so
    they write into a single mutable {!hook_accumulator} during
    Agent.run execution. After the run returns, the turn reads its fields
    directly. *)

open Keeper_agent_tool_surface
open Keeper_agent_result

type delivered_source_invalidations =
  { keepers_dir : string
  ; invalidations : Keeper_memory_source_current.delivered_invalidation list
  }

type request_capture =
  | Prepared of
      { runtime_attempt : string * string * int
      ; turn : int
      ; wire : Llm_provider.Request_wire_observer.observation
      ; observe_first : Keeper_reply_capture.id -> Keeper_request_prefix.t
      }
  | Answered of Keeper_provider_input_snapshot.reservation

type hook_accumulator =
  { mutable meta : Keeper_meta_contract.keeper_meta
  ; mutable tool_calls : tool_call_detail list
  ; mutable current_turn : int
  ; mutable request_capture : request_capture option
  ; mutable native_response_seen : bool
  ; mutable tool_surface : tool_surface_metrics
  ; mutable requested_tool_names : string list
  ; mutable prompt_blocks : Turn_record.prompt_block list
  ; mutable extra_system_context_assembly : Keeper_context_assembly.t option
    (** The renderer-issued proof from the latest assembly. [None] means the
        assembly hook has not produced a value yet. Prefix coverage and empty
        carrier presence are preserved inside the immutable proof. *)
  ; mutable injected_context_bytes : int option
  ; mutable issued_prompt_id : Agent_core_sha256.t option
  ; mutable issued_ordinary_digest :
      (string * Keeper_memory_os_recall.ordinary_digest_proof) option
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
  ; current_turn = 0
  ; request_capture = None
  ; native_response_seen = false
  ; tool_surface
  ; requested_tool_names = []
  ; prompt_blocks = []
  ; extra_system_context_assembly = None
  ; injected_context_bytes = None
  ; issued_prompt_id = None
  ; issued_ordinary_digest = None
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

let clear_request_capture acc = acc.request_capture <- None

let prepare_request_capture acc ~runtime_attempt ~observe_first wire =
  acc.request_capture <- Some (Prepared { runtime_attempt; turn = acc.current_turn; wire; observe_first })
;;

let reserve_response_capture acc ~runtime_attempt ~turn =
  let first = not acc.native_response_seen in
  acc.native_response_seen <- true;
  let pending = acc.request_capture in
  clear_request_capture acc;
  match pending with
  | Some (Prepared request)
    when request.turn = turn && runtime_attempt = Some request.runtime_attempt ->
    let id, reservation = Keeper_provider_input_snapshot.reserve request.wire in
    acc.request_capture <- Some (Answered reservation);
    Some (lazy (if first then request.observe_first id else Keeper_request_prefix.unpaired id))
  | Some (Prepared _ | Answered _) | None -> None
;;

let take_response_capture acc =
  let pending = acc.request_capture in
  clear_request_capture acc;
  match pending with
  | Some (Answered reservation) -> Some reservation
  | Some (Prepared _) | None -> None
;;

let record_assembly acc ~prompt_blocks assembly =
  clear_request_capture acc;
  acc.prompt_blocks <- prompt_blocks;
  acc.extra_system_context_assembly <- Some assembly;
  acc.injected_context_bytes <- None
;;

let extra_system_context_receipt (acc : hook_accumulator) =
  Option.bind acc.extra_system_context_assembly
    (fun assembly -> assembly.Keeper_context_assembly.receipt)
;;

let record_requested_tool_names (acc : hook_accumulator) requested =
  acc.requested_tool_names <- requested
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
