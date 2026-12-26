open Keeper_approval_queue_rules_types
module Exact_output = Agent_core.Exact_output
open Result.Syntax

module Registry = Runtime_exact_output_registry
module Schema = Keeper_structured_output_schema

let lane_id = Standalone_lane.to_id Standalone_lane.Hitl_auto_judge

let system_prompt = Hitl_judge_original.system_prompt

(* The three messages of the judgment request are spelled once, in
   [Hitl_judge_original]. *)
let messages_for_summary ~system_prompt ~context_bundle =
  Hitl_judge_original.messages_of
    ~system_prompt
    ~output_contract:(Hitl_judge_original.canonical_output_contract ())
    ~context_bundle
;;

let output_requirement =
  Exact_output.make_output_requirement
    ~schema:Schema.hitl_context_summary_schema
    ~minimum_guarantee:Exact_output.Json_syntax
;;

type prepared_flow =
  { entry : pending_approval
  ; generated_at : float
  ; slots : Exact_lane_slots.t list
  ; system_prompt : string
  ; context_bundle : Yojson.Safe.t
  }

(* A CLI slot is asked one prompt: the output contract and the context bundle,
   the same bytes the HTTP messages carry after the system prompt. *)
let cli_prompt ~context_bundle =
  Hitl_judge_original.canonical_output_contract () ^ "\n\n" ^ Yojson.Safe.to_string context_bundle
;;

let registry_error error =
  "HITL exact-output registry unavailable: " ^ Registry.publication_error_to_string error
;;

let lane_error error =
  "HITL exact-output lane unavailable: " ^ Registry.lane_resolution_error_to_string error
;;

let flow_candidates slots =
  let rec loop candidates = function
    | [] -> Ok (List.rev candidates)
    | Registry.Cli { runtime_id = _ } :: rest -> loop candidates rest
    | Registry.Http (slot : Registry.selected_slot) :: rest ->
      (match
         Exact_output.make_flow_candidate
           ~id:slot.slot_id
           ~admitted_target:slot.admitted_target
       with
       | Ok candidate -> loop (candidate :: candidates) rest
       | Error Exact_output.Blank_flow_candidate_id ->
         Error "HITL exact-output lane contains a blank slot id")
  in
  loop [] slots
;;

let official_client_slot = function
  | Registry.Cli { runtime_id } -> Fusion_official_client.is_official_client ~runtime_id
  | Registry.Http (_ : Registry.selected_slot) -> false
;;

(* The Gate leaves the place in the row, beside the turn that made the call. *)
let tells_place (entry : pending_approval) =
  Option.bind
    entry.request_context
    (Json_util.assoc_member_opt Keeper_gate_types.destination_key)
  |> Option.is_some
;;

let prepare_flow
      ~(entry : pending_approval)
  =
  (* Read once, for the question and for the text that explains it. A judge that may not
     read more is asked as it was before there was more to read, in the same order. *)
  let reads_results = File_setting.(read judge_reads_instructions_and_results) in
  let* context_bundle =
    Hitl_summary_request.capture_context_bundle ~reads_results ~entry
    |> Lane_addon_action.canonical
  in
  let context_bundle =
    if reads_results
    then Hitl_summary_request.shared_first context_bundle
    else context_bundle
  in
  let tells_results =
    match Hitl_summary_request.request_context_told context_bundle with
    | Some turn ->
      (* The same prompt also explains an unknown tool before the first call. *)
      Hitl_summary_request.results_told turn
      || Option.is_some (Json_util.assoc_member_opt Keeper_gate_types.tool_description_key turn)
    | None -> false
  in
  let* system_prompt =
    system_prompt
      ~tells_place:(tells_place entry)
      ~tells_instructions:
        (Option.is_some (Hitl_summary_request.instructions_told context_bundle))
      ~tells_results
    |> Result.map_error (fun detail ->
      "HITL Gate judgment prompt unavailable: " ^ detail)
  in
  let* registry =
    Registry.current ()
    |> Result.map_error registry_error
  in
  let* resolved =
    Registry.resolve_lane registry ~lane_id
    |> Result.map_error lane_error
  in
  match Exact_lane_slots.of_resolved_lane resolved with
  | [] -> Error "HITL exact-output lane has no slots"
  | (_ : Exact_lane_slots.t) :: (_ : Exact_lane_slots.t list) as slots ->
    Ok { entry; generated_at = Time_compat.now (); slots; system_prompt; context_bundle }
;;

let snapshot_topology_readiness () =
  let reads_results = File_setting.(read judge_reads_instructions_and_results) in
  (* The longest of the texts, so that none is missing when a call needs it. *)
  let* system_prompt =
    system_prompt
      ~tells_place:true
      ~tells_instructions:reads_results
      ~tells_results:reads_results
  in
  let* registry = Registry.current () |> Result.map_error registry_error in
  let* resolved =
    Registry.resolve_lane registry ~lane_id
    |> Result.map_error lane_error
  in
  let* candidates = flow_candidates resolved.slots in
  match candidates with
  | [] ->
    if List.exists official_client_slot resolved.slots
    then Ok ()
    else Error "HITL exact-output lane has no usable HTTP or official-client candidates"
  | first :: rest ->
    Exact_output.snapshot_flow
      ~first
      ~rest
      ~messages:
        (messages_for_summary
           ~system_prompt
           ~context_bundle:(`Assoc []))
      output_requirement
    |> Result.map (fun _ -> ())
    |> Result.map_error (fun _ ->
      "HITL exact-output readiness snapshot failed")
;;
