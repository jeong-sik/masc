module Exact = Agent_core.Exact_output
module Slots = Exact_lane_slots
module Walk = Exact_lane_walk
module Visit = Exact_lane_slot_visit
module Outcome = Exact_lane_slot_outcome
module Types = System_one_types

open Result.Syntax

type t =
  { name : string
  ; base_path : string
  ; routing : Runtime.Routing.snapshot
  ; first : Slots.t
  ; rest : Slots.t list
  }

let resolve host ~name =
  let base_path = Runtime_account_access.host_base_path host in
  let* order =
    Runtime_order_slots.resolve ~order:(Some name)
    |> Result.map_error Runtime_order_slots.unavailable_to_string
  in
  match Runtime.exact_output_registry_stale (), Slots.of_resolved_lane order with
  | Some _, _ -> Error "the active model registry does not match the saved configuration"
  | None, [] -> Error (Printf.sprintf "no account of order %S takes a decision" name)
  | None, first :: rest -> Ok { name; base_path; routing = Runtime.Routing.capture (); first; rest }
;;

let name t = t.name

type target =
  { destination_uri : string
  ; model : string
  }

let target = function
  | Slots.Http_slot slot ->
    let binding = Exact.admitted_target_binding slot.admitted_target in
    { destination_uri = binding.endpoint; model = binding.model_id }
  | Slots.Cli_slot { runtime_id; runtime } ->
    let model =
      match runtime with
      | Some runtime -> runtime.model.api_name
      | None -> runtime_id
    in
    { destination_uri = "masc:runtime/" ^ Uri.pct_encode runtime_id; model }
;;

let targets t = target t.first, List.map target t.rest

(* A reload can point the same slot id at another account. Runtime keeps a
   published candidate across a save only when the binding still agrees.
   Use the actual routing snapshots rather than the public display URLs. *)
let same_targets before after =
  let same_slot left right =
    let id = Slots.id left in
    String.equal id (Slots.id right)
    && (match Runtime.Routing.get_runtime_by_id before.routing id,
              Runtime.Routing.get_runtime_by_id after.routing id with
        | Some old, Some current ->
          Runtime_candidate_backpressure.same_published_candidate
            old.candidate_backpressure current.candidate_backpressure
        | None, _ | Some _, None -> false)
  in
  String.equal before.base_path after.base_path
  && same_slot before.first after.first
  && List.equal same_slot before.rest after.rest
;;

type non_dispatch =
  | Policy_changed
  | Request_withdrawn
  | Local_failure of string
  | Account_held
  | Seats_full

let non_dispatch_detail = function
  | Policy_changed -> "the decision settings changed before dispatch"
  | Request_withdrawn -> "the caller withdrew this decision before dispatch"
  | Local_failure detail -> detail
  | Account_held -> "account held until its stated reset"
  | Seats_full -> "all seats were in use"
;;

type withdrawal =
  { requested : unit -> bool
  ; await : unit -> unit
  }

let check_dispatch ?withdrawal ~is_current () =
  match withdrawal with
  | Some job when job.requested () -> Error Request_withdrawn
  | None | Some _ -> if is_current () then Ok () else Error Policy_changed
;;

type slot_refusal = string Outcome.unanswered
type refusal =
  | Before_dispatch of non_dispatch
  | Slot of slot_refusal

let slot_detail : slot_refusal -> string = function
  | Refused (Sized Input_too_large) -> "input too large"
  | Refused (Sized Output_over_reserve) -> "output too large"
  | Refused (Sized Window_reached) -> "context window reached"
  | Refused Unsized -> "request refused"
  | Silent Not_called -> "not called"
  | Silent Unavailable -> "runtime unavailable"
  | Silent Busy -> "account busy"
  | Silent Overdue -> "request overdue"
  | Silent Lost -> "request lost"
  | Silent (Unusable detail) -> detail
;;

let local_failure cause =
  Local_failure
    (Exact.flow_execution_error_to_string
       ~callback_error_to_string:non_dispatch_detail
       ~raw_response_to_string:(fun _ -> "response omitted") cause
     |> Observability_redact.redact_text)
;;

(* A stop belongs to the host or a withdrawn job. It is not a refusal
   from the server the walk was about to ask. *)
let stopped_reason : (string, non_dispatch, non_dispatch) Slots.stop -> non_dispatch = function
  | Record_failed cause | Wait_ended cause -> cause
  | Http_unstartable { reason; _ } -> Local_failure ("could not start a decision flow: " ^ reason)
  | Http_stopped { error = Exact.Flow_execution_terminal { cause; prior_rejections }; _ } ->
    (match cause with
     | Flow_before_measurement_dispatch_callback_failed { cause = stop; _ }
     | Flow_before_dispatch_callback_failed { cause = stop; _ } ->
       if List.is_empty prior_rejections then stop else local_failure cause
     | Flow_attempt_already_started _ | Flow_attempt_start_failed _
     | Flow_measurement_start_failed _ | Flow_measurement_terminal_callback_failed _
     | Flow_before_advance_callback_failed _ | Flow_candidates_exhausted _
     | Flow_exact_execution_failed _ -> local_failure cause)
  | Http_stopped { error = Exact.Flow_semantic_candidates_exhausted { rejections; _ }; _ } ->
    Local_failure rejections.first.rejection
;;

type answer =
  { target : target
  ; response : Types.eval_response
  ; request_body_sha256 : string
  ; passed : (target * refusal) list
  }

(* The same offered labels constrain the schema and the decoder. A client
   may ignore the schema. Reject extra, missing or duplicate question IDs
   and unoffered values before the walk accepts an answer. *)
let request ~state ~questions =
  let rec choices seen = function
    | [] -> Ok (List.rev seen)
    | (_, (Types.Score _ | Types.Noul _)) :: _ ->
      Error "a decision order accepts only choice questions"
    | (id, Types.Choice { criteria; _ }) :: rest ->
      if List.mem_assoc id seen || criteria = [] then Error "invalid decision questions"
      else choices ((id, List.map fst criteria) :: seen) rest
  in
  let* choices = choices [] questions in
  let* () = if choices = [] then Error "no decision questions" else Ok () in
  let ids = List.map fst choices in
  let properties =
    List.map (fun (id, labels) ->
      id, `Assoc [ "type", `String "string"; "enum", Json_encode.string_list labels ]) choices
  in
  let schema =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc properties
      ; "required", Json_encode.string_list ids
      ; "additionalProperties", `Bool false
      ]
  in
  let fields = List.map (fun (id, q) -> id, Types.question_to_yojson q) questions in
  let json = `Assoc [ "state", state; "questions", `Assoc fields ] in
  let* _, prompt =
    Prompt_registry.resolve_and_render_prompt_template
      ~required_variables:[ "request_json" ] Prompt_names.judge_decision
      [ "request_json", Yojson.Safe.to_string json ]
  in
  let decode = function
    | `Assoc answers when
        List.sort String.compare (List.map fst answers) = List.sort String.compare ids ->
      let rec read acc = function
        | [] -> Ok (List.rev acc)
        | (id, labels) :: rest ->
          (match List.assoc_opt id answers with
           | Some (`String label) when List.mem label labels ->
             read ((id, Types.Model_choice label) :: acc) rest
           | _ -> Error "the model did not choose an offered label")
      in
      read [] choices
    | _ -> Error "the model did not answer each question exactly once"
  in
  Ok (prompt, Exact.make_output_requirement ~schema ~minimum_guarantee:Json_syntax, decode)
;;

let rejected = function
  | Walk.Held { slot; _ } -> target slot, Before_dispatch Account_held
  | Walk.Failed { slot; _ } as failed ->
    let bodies = { Visit.empty_or_partial = "incomplete output"; not_json = "invalid JSON" } in
    let refusal =
      match Visit.of_passed failed with
      | Error cause -> Before_dispatch (local_failure cause)
      | Ok (Visit.Http_visit (_, visit)) -> Slot (Visit.classify_unanswered bodies (Http visit))
      | Ok (Visit.Cli_visit (_, visit)) -> Slot (Visit.classify_unanswered bodies (Cli visit))
    in
    target slot, refusal
;;

let passed = function
  | Walk.Ruled_out slot -> rejected slot
  | Walk.Seats_full slot -> target slot, Before_dispatch Seats_full
;;

let ask ?withdrawal ~is_current ~clock ~state ~questions t =
  let before_send _ = check_dispatch ?withdrawal ~is_current () in
  let rec await_policy () =
    let after = Runtime.catalogue_revision () in
    if is_current () then (
      ignore (Runtime.await_catalogue_change ~after : int);
      await_policy ())
    else Policy_changed
  in
  let await_stop () =
    match withdrawal with
    | None -> await_policy ()
    | Some job ->
      Eio.Fiber.first await_policy (fun () -> job.await (); Request_withdrawn)
  in
  let fail reason = Error ((target t.first, reason), []) in
  match Eio_context.get_net_opt (), request ~state ~questions with
  | None, _ -> fail (Before_dispatch (Local_failure "network context is unavailable"))
  | Some _, Error detail -> fail (Before_dispatch (Local_failure detail))
  | Some net, Ok (prompt, requirement, decode) ->
    let validate_http success =
      match decode (Exact.flow_success_output success).output with
      | Ok answers -> Exact.Accept answers
      | Error reason -> Exact.Reject_and_advance reason
    in
    match Slots.walk ~net ~clock ~await_stop ~base_dir:t.base_path ~codex_tools:`None
            ~caller:Standalone_lane.Keeper_work
            ~messages:[ Llm_provider.Types.user_msg prompt ] ~requirement
            ~cli_request:(Some { Slots.system_prompt = ""; prompt })
            ~before_measurement_dispatch:before_send ~on_measurement_terminal:(fun _ -> Ok ())
            ~before_dispatch:before_send ~validate_http ~validate_cli:decode
            ~before_cli_visit:(fun ~runtime_id:_ -> before_send ())
            ~on_failed:(fun ~failed:_ -> Ok ())
            ~on_advance:(fun ~failed:_ ~next:_ -> before_send ())
            (t.first :: t.rest)
    with
    | Walk.Answered { slot; value; passed = earlier } ->
      let answers, request_body_sha256, usage =
        match value with
        | Slots.Http_answered { success; _ } ->
          let output = Exact.flow_success_output success.transport_success in
          let usage =
            Option.map (fun (u : Llm_provider.Types.api_usage) ->
              { Types.input_tokens = u.input_tokens; output_tokens = u.output_tokens }) output.usage
          in
          success.accepted, Exact.receipt_request_body_sha256 output.receipt, usage
        | Slots.Cli_answered { accepted; _ } ->
          let submitted = Keeper_lane_cli_oneshot.prompt_with_schema ~requirement ~prompt in
          accepted, Agent_core_sha256.hex submitted, None
      in
      let target = target slot in
      let response = { Types.model = target.model; answers; usage } in
      Ok { target; response; request_body_sha256; passed = List.map passed earlier }
    | Walk.Exhausted { passed = first :: rest; _ } ->
      Error (rejected first, List.map rejected rest)
    | Walk.Exhausted { passed = []; _ } -> fail (Slot (Outcome.Silent Not_called))
    | Walk.Stopped { slot; passed = earlier; stop } ->
      let stopped = target slot, Before_dispatch (stopped_reason stop) in
      match List.map passed earlier with
      | [] -> Error (stopped, [])
      | first :: rest -> Error (first, rest @ [ stopped ])
;;
