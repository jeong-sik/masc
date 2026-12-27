(* See the interface. *)

module Exact = Agent_core.Exact_output
module Laws = Tool_cable_laws
module Names = Patch_walk_names
module Slots = Exact_lane_slots
module Walk = Exact_lane_walk

type verdict = (Patch_walk_laws.block_reason, string) Laws.verdict
type judgment = (Patch_walk_laws.block_reason, string, Patchbay_judges.silence) Laws.judgment

(* --- What a judge answers --- *)

(* The verdict and its reason are one value, so no answer can hold a reason for
   a call that runs, or stop a call without one. *)
type answer =
  | Run
  | Ask_person
  | Stop of Patch_walk_laws.block_reason

let answers = Run :: Ask_person :: List.map (fun reason -> Stop reason) Names.all_block_reasons

let answer_name = function
  | Run -> "run"
  | Ask_person -> "ask_person"
  | Stop reason -> "stop_" ^ Names.block_reason_name reason
;;

let answer_of_verdict : verdict -> answer = function
  | Laws.Run_it -> Run
  | Laws.Ask_a_person (_ : string) -> Ask_person
  | Laws.Stop_it (reason, (_ : string)) -> Stop reason
;;

let verdict_names = List.map answer_name answers
let note_key = "note"
let verdict_key = "verdict"

let answer_schema =
  let text fields = `Assoc (("type", `String "string") :: fields) in
  `Assoc
    [ "type", `String "object"
    ; ( "properties"
      , `Assoc
          [ note_key, text []
          ; verdict_key, text [ "enum", `List (List.map (fun name -> `String name) verdict_names) ]
          ] )
    ; "required", `List [ `String note_key; `String verdict_key ]
    ; "additionalProperties", `Bool false
    ]
;;

let verdict_of_json json =
  let open Result.Syntax in
  let surface = "answer" in
  match json with
  | `Assoc fields ->
    let* () =
      Json_util.reject_unknown_fields ~surface ~allowed:[ note_key; verdict_key ] fields
    in
    let* name = Json_util.require_field_string ~surface verdict_key fields in
    let noted verdict =
      Result.map verdict (Json_util.require_field_string ~surface note_key fields)
    in
    (match List.find_opt (fun answer -> String.equal (answer_name answer) name) answers with
     | None -> Error (surface ^ "." ^ verdict_key ^ " is none of the verdicts")
     | Some Run ->
       (match List.assoc_opt note_key fields with
        | Some (`String (_ : string)) -> Ok Laws.Run_it
        | Some _ | None -> Error (surface ^ "." ^ note_key ^ " must be a string"))
     | Some Ask_person -> noted (fun note -> Laws.Ask_a_person note)
     | Some (Stop reason) -> noted (fun note -> Laws.Stop_it (reason, note)))
  | _ -> Error (surface ^ " is not a JSON object")
;;

(* --- The question --- *)

type question =
  { system : string
  ; message : string
  }

let question ~(judge : Patchbay_judges.judge) ~tells_place ~tells_results ~turn ~call =
  let open Result.Syntax in
  let render ~required key variables =
    Prompt_registry.resolve_and_render_prompt_template
      ~required_variables:required
      key
      variables
    |> Result.map snd
  in
  let* input_speaker = render ~required:[] Prompt_names.judge_input_speaker [] in
  let* destination =
    Judge_field.explained ~told:tells_place Prompt_names.judge_destination
  in
  let* results =
    Judge_field.either
      ~told:tells_results
      Prompt_names.judge_tool_call_results
      ~untold:Prompt_names.judge_tool_call_results_unseen
  in
  (* An operator who rewrites the prompt may leave out what the marks, the places
     or the finished calls mean. A judge without its instructions, the turn or the
     call has nothing to judge. *)
  let* system =
    render
      ~required:[ "instructions" ]
      Prompt_names.judge_tool_call
      [ "instructions", judge.instructions
      ; "input_speaker", input_speaker
      ; "destination", destination
      ; "results", results
      ]
  in
  let+ message =
    render
      ~required:[ "turn"; "call" ]
      Prompt_names.judge_tool_call_message
      [ "turn", String_util.escape_xml_text turn; "call", String_util.escape_xml_text call ]
  in
  { system; message }
;;

(* --- The walk over the models of the order --- *)

(* Nothing is kept before a dispatch or an advance, so no callback of the walk
   fails. *)
type no_record_error = |

let proceed (_ : 'a) : (unit, no_record_error) result = Ok ()
let no_record_error_text : no_record_error -> string = function _ -> .

let requirement =
  Exact.make_output_requirement ~schema:answer_schema ~minimum_guarantee:Exact.Json_syntax
;;

let validate_http success : (verdict, string) Exact.semantic_verdict =
  match verdict_of_json (Exact.flow_success_output success).output with
  | Ok verdict -> Exact.Accept verdict
  | Error rejection -> Exact.Reject_and_advance rejection
;;

let walk ?runner ~net ~clock ~base_path { system; message } slots =
  Slots.walk
    ?runner
    ~net
    ~clock
    ~base_dir:base_path
    ~admission_class:(Standalone_lane.admission_class_of_caller Standalone_lane.Keeper_work)
    ~messages:[ Llm_provider.Types.system_msg system; Llm_provider.Types.user_msg message ]
    ~requirement
    ~cli_request:(Some { Slots.system_prompt = system; prompt = message })
    ~before_measurement_dispatch:proceed
    ~on_measurement_terminal:proceed
    ~before_dispatch:proceed
    ~validate_http
    ~validate_cli:verdict_of_json
    ~before_cli_visit:(fun ~runtime_id:(_ : string) -> proceed ())
    ~on_failed:(fun ~failed:_ -> proceed ())
    ~on_advance:(fun ~failed:_ ~next:(_ : Slots.t) -> proceed ())
    slots
;;

(* Why a model gave no verdict, for the log. The body of an answer can hold what
   the turn told, so it is named by its digest and never quoted. *)
let flow_error_text : (no_record_error, string) Exact.validated_flow_error -> string = function
  | Exact.Flow_semantic_candidates_exhausted { rejections; evidence = _ } ->
    rejections.first.rejection
  | Exact.Flow_execution_terminal { cause; prior_rejections = _ } ->
    Exact.flow_execution_error_to_string
      ~callback_error_to_string:no_record_error_text
      ~raw_response_to_string:Exact.raw_response_sha256_to_string
      cause
;;

let failure_text : (string, no_record_error) Slots.failure -> string = function
  | Slots.Http_failed { slot_id; error } -> slot_id ^ ": " ^ flow_error_text error
  | Slots.Http_unfit { slot_id; reason } -> slot_id ^ ": " ^ reason
  | Slots.Cli_failed
      { runtime_id
      ; failure = Keeper_lane_cli_oneshot.Invalid_json_output { runtime_id = _; detail = _ }
      } ->
    (* Its detail quotes the start of the answer. *)
    runtime_id ^ ": the answer is no JSON"
  | Slots.Cli_failed
      { runtime_id = _
      ; failure =
          ( Keeper_lane_cli_oneshot.Unknown_runtime _
          | Keeper_lane_cli_oneshot.Not_an_official_client _
          | Keeper_lane_cli_oneshot.Execution_failed _
          | Keeper_lane_cli_oneshot.Invalid_domain_output _
          | Keeper_lane_cli_oneshot.Held _ ) as failure
      } -> Keeper_lane_cli_oneshot.failure_to_string failure
  | Slots.Cli_rejected { runtime_id; rejection } -> runtime_id ^ ": " ^ rejection
  | Slots.Cli_unfit { runtime_id } -> runtime_id ^ ": the question does not fit one prompt"
  | Slots.Cli_seats_unpublished { runtime_id; provider_id } ->
    runtime_id ^ ": account " ^ provider_id ^ " published no seats"
;;

let passed_text = function
  | Walk.Held { slot; until } ->
    Slots.id slot
    ^ ": not called, its provider waits until "
    ^ Runtime_candidate_standing.provider_hold_until_text until
  | Walk.Failed { slot = (_ : Slots.t); failure } -> failure_text failure
;;

let stop_text : (string, no_record_error, Slots.no_wait_end) Slots.stop -> string = function
  | Slots.Http_unstartable { slot_id; reason } -> slot_id ^ ": " ^ reason
  | Slots.Http_stopped { slot_id; error } -> slot_id ^ ": " ^ flow_error_text error
  | Slots.Record_failed _ -> .
  | Slots.Wait_ended _ -> .
;;

(* The model that answered and its verdict, or why there is none: for the call,
   and in words for the log. *)
let asked
      ?runner
      ~base_path
      ~(judge : Patchbay_judges.judge)
      ~tells_place
      ~tells_results
      ~turn
      ~call
      ()
  =
  let open Result.Syntax in
  let* question =
    question ~judge ~tells_place ~tells_results ~turn ~call
    |> Result.map_error (fun detail -> Patchbay_judges.No_verdict, detail)
  in
  let* order =
    Runtime_order_slots.resolve ~order:judge.order
    |> Result.map_error (fun unavailable ->
      Patchbay_judges.Nobody_to_ask, Runtime_order_slots.unavailable_to_string unavailable)
  in
  match
    Slots.of_resolved_lane order, Eio_context.get_net_opt (), Eio_context.get_clock_opt ()
  with
  | [], _, _ ->
    Error (Patchbay_judges.Nobody_to_ask, "no account of its order takes a question of the host")
  | _ :: _, None, _ | _ :: _, _, None ->
    Error (Patchbay_judges.Nobody_to_ask, "the process has no network yet")
  | (_ :: _ as slots), Some net, Some clock ->
    (match walk ?runner ~net ~clock ~base_path question slots with
     | Walk.Answered
         { slot = _; value = Slots.Http_answered { slot_id; success }; passed = _ } ->
       Ok (slot_id, success.accepted)
     | Walk.Answered
         { slot = _; value = Slots.Cli_answered { runtime_id; accepted }; passed = _ } ->
       Ok (runtime_id, accepted)
     | Walk.Exhausted { passed; standing } ->
       let silence =
         match standing with
         | Walk.Every_slot_resting -> Patchbay_judges.Every_model_resting
         | Walk.Not_every_slot_resting -> Patchbay_judges.No_verdict
       in
       Error (silence, String.concat "; " (List.map passed_text passed))
     | Walk.Stopped { slot = _; stop; passed = _ } ->
       Error (Patchbay_judges.No_verdict, stop_text stop))
;;

let ask
      ?runner
      ~base_path
      ~keeper_name
      ~patch_id
      ~(judge : Patchbay_judges.judge)
      ~call_id
      ~tells_place
      ~tells_results
      ~turn
      ~call
      ()
  =
  let began_at = Time_compat.now () in
  let judge_id = Patchbay_first_class.slug_to_string judge.id in
  let silent (silence, detail) =
    Log.Keeper.warn
      ~keeper_name
      "patch %s: judge %s gave no verdict on tool call %s after %.1fs: %s"
      patch_id
      judge_id
      call_id
      (Time_compat.now () -. began_at)
      detail;
    Laws.Said_nothing silence
  in
  (* The wait for a busy account has no limit, and this line says meanwhile what
     the Keeper waits for. *)
  Log.Keeper.info
    ~keeper_name
    "patch %s: judge %s is asked about tool call %s"
    patch_id
    judge_id
    call_id;
  match asked ?runner ~base_path ~judge ~tells_place ~tells_results ~turn ~call () with
  | Ok (answered_by, verdict) ->
    Log.Keeper.info
      ~keeper_name
      "patch %s: judge %s said %s to tool call %s in %.1fs, through %s"
      patch_id
      judge_id
      (answer_name (answer_of_verdict verdict))
      call_id
      (Time_compat.now () -. began_at)
      answered_by;
    Laws.Said verdict
  | Error unanswered -> silent unanswered
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    silent (Patchbay_judges.No_verdict, Printexc.to_string exn)
;;
