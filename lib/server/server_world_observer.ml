module Fields = Json_decode_fields
module Refusal = Server_refusal
module Slots = Exact_lane_slots
module Walk = Exact_lane_walk
module Exact = Agent_core.Exact_output
module Failure = Exact_lane_failure

open Result.Syntax

(* The client sends a small selection from the same reads it draws. A position
   is local to this question. Neither the client nor the model can turn one
   into a read of another record. *)
type mode = Observe | Imagine

type question =
  { message : string
  ; count : int
  ; required_sources : int list
  }

let mask text = Secret_key_name.mask_read_text ~redact:Prose_text_mask.redact text

let nonblank json name =
  let* value = Fields.required_string_field json name in
  if String.equal (String.trim value) "" || not (String.is_valid_utf_8 value)
  then Error (name ^ " must be nonblank text")
  else Ok (mask value)
;;

let excerpt json =
  let* _ = Fields.object_fields ~context:"excerpt" ~required:[ "kind"; "text" ] json in
  let* kind = Fields.required_string_field json "kind" in
  match kind with
  | "turn" | "task" | "goal" | "memory" | "board" | "candle" ->
    let+ text = nonblank json "text" in
    (* Mask the entire record before fitting its title, change and detail
       into a model excerpt. A secret can straddle the cut. *)
    kind, String_util.(utf8_truncate ~max_chars:720 ~suffix:"…" text |> to_string)
  | _ -> Error "unknown world source"
;;

let numbered index (kind, text) =
  `Assoc [ "n", `Int (index + 1); "kind", `String kind; "text", `String text ]
;;

let question body =
  let* fields = Server_json_object_body.fields body in
  let json = `Assoc fields in
  let* _ =
    Fields.object_fields
      ~context:"world observation"
      ~required:[ "mode"; "theme"; "question"; "focus"; "evidence" ]
      ~optional:[ "compare_to" ]
      json
  in
  let* mode = Fields.required_string_field json "mode" in
  let* mode =
    match mode with
    | "observe" -> Ok Observe
    | "imagine" -> Ok Imagine
    | _ -> Error "unknown observation mode"
  in
  let* theme = nonblank json "theme" in
  let* words = Fields.required_nullable_nonblank_string_field json "question" in
  let* focus = Fields.required_nullable_int_field json "focus" in
  let* compare_to = Fields.optional_int_field json "compare_to" in
  let* rows = Fields.required_list_field json "evidence" in
  let* rows = Fields.decode_list "evidence" excerpt rows in
  let count = List.length rows in
  let* required_sources =
    match focus, compare_to, rows with
    | None, None, _ -> Ok []
    | Some n, None, _ when n >= 1 && n <= count -> Ok [ n ]
    | Some 1, Some 2, [ ("memory", _); ("memory", _) ] -> Ok [ 1; 2 ]
    | _ -> Error "the focus or comparison does not match the records"
  in
  (* The front page has at most three Keeper → Task → Goal paths, three
     memory changes, a Board post, a leading Task and its Goal, a leading
     Goal of its own, and a ledger entry. *)
  if count = 0 || count > 17
  then Error "a scene needs between one and seventeen records"
  else if String_util.utf8_length theme > 128
          || Option.exists (fun text -> not (String.is_valid_utf_8 text) || String_util.utf8_length text > 2048) words
  then Error "expected a short title and question"
  else (
    let+ task =
      match mode, words with
      | Observe, _ -> Ok "observe"
      | Imagine, Some _ -> Ok "imagine"
      | Imagine, None -> Error "an imagined scene needs a question"
    in
    let message =
      `Assoc
        [ "mode", `String task
        ; "theme", `String theme
        ; "question", Json_encode.option (fun text -> `String (mask text)) words
        ; "focus", Json_encode.option (fun n -> `Int n) focus
        ; "compare_to", Json_encode.option (fun n -> `Int n) compare_to
        ; "evidence", `List (List.mapi numbered rows)
        ]
      |> Yojson.Safe.to_string
    in
    { message; count; required_sources })
;;

let answer_fields = [ "text"; "sources" ]

let requirement =
  let sources =
    `Assoc [ "type", `String "array"; "items", `Assoc [ "type", `String "integer" ] ]
  in
  let schema =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "text", `Assoc [ "type", `String "string" ]; "sources", sources ]
      ; "required", `List (List.map (fun name -> `String name) answer_fields)
      ; "additionalProperties", `Bool false
      ]
  in
  Exact.make_output_requirement ~schema ~minimum_guarantee:Exact.Json_syntax
;;

let decode ~count ~required_sources json =
  let* _ = Fields.object_fields ~context:"world answer" ~required:answer_fields json in
  let* text = nonblank json "text" in
  let* rows = Fields.required_list_field json "sources" in
  let position = function
    | `Int n when n >= 1 && n <= count -> Ok n
    | _ -> Error "reference outside this scene"
  in
  let* sources = Fields.decode_list "sources" position rows in
  if List.is_empty sources
     || List.length (List.sort_uniq Int.compare sources) <> List.length sources
     || not (List.for_all (fun n -> List.mem n sources) required_sources)
  then Error "expected distinct sources including every selected record"
  else Ok (text, sources)
;;

let result runtime (text, sources) =
  `Assoc
    [ "runtime_id", `String runtime
    ; "text", `String text
    ; "sources", `List (List.map (fun n -> `Int n) sources)
    ]
;;

let unavailable message = Refusal.make Refusal.Code.Service_unavailable message

let proceed _ =
  Eio.Fiber.check ();
  Ok ()
;;

(* Never log model text, provider error bodies or the question. The class
   tells the operator whether to look at access, the input or the answer. *)
let reason = function
  | Failure.Transient -> "transient"
  | Failure.Auth_refused -> "authentication"
  | Failure.Configuration_refused -> "configuration"
  | Failure.Input_refused _ -> "input"
  | Failure.Output_unusable -> "unusable output"
  | Failure.Output_limit -> "output limit"
;;

let http_failure = function
  | Exact.Flow_semantic_candidates_exhausted _ -> "answer or citation rejected"
  | Exact.Flow_execution_terminal { cause; _ } ->
    (match cause with
     | Exact.Flow_exact_execution_failed { cause; _ } -> reason (Failure.execution cause.cause)
     | Exact.Flow_candidates_exhausted { rejection; _ } -> reason (Failure.candidate rejection)
     | Exact.Flow_attempt_already_started _ | Exact.Flow_attempt_start_failed _
     | Exact.Flow_measurement_start_failed _ | Exact.Flow_before_measurement_dispatch_callback_failed _
     | Exact.Flow_measurement_terminal_callback_failed _ | Exact.Flow_before_dispatch_callback_failed _
     | Exact.Flow_before_advance_callback_failed _ -> "dispatch")
;;

let log_failure failed =
  let slot, why =
    match failed with
    | Slots.Http_failed { slot_id; error } -> slot_id, http_failure error
    | Slots.Http_unfit { slot_id; _ } -> slot_id, "configuration"
    | Slots.Cli_failed { runtime_id; failure } -> runtime_id, reason (Failure.cli_failure failure)
    | Slots.Cli_rejected { runtime_id; _ } -> runtime_id, "answer or citation rejected"
    | Slots.Cli_unfit { runtime_id } -> runtime_id, "input"
    | Slots.Cli_seats_unpublished { runtime_id; _ } -> runtime_id, "no seats"
  in
  Log.Server.warn "world observer model=%s failure=%s" slot why
;;

(* [on_failed] runs before the next wait, even if that wait is cancelled.
   Only a failure that left no slot did not reach it. If the last step
   merely held the remaining slots, the earlier failure was already heard. *)
let log_terminal_failure passed =
  match List.rev passed with
  | Walk.Failed { failure; _ } :: _ -> log_failure failure
  | Walk.Held _ :: _ | [] -> ()
;;

let answer ~base_path body =
  let* { message; count; required_sources } =
    question body |> Result.map_error (fun _ -> Refusal.make Refusal.Code.Invalid_request "장면과 질문을 확인해 주세요.")
  in
  let* system =
    Prompt_registry.render_prompt_template Prompt_names.world_observer []
    |> Result.map_error (fun _ -> unavailable "월드 해설 프롬프트를 읽을 수 없습니다.")
  in
  let* order =
    Runtime_order_slots.resolve ~order:None
    |> Result.map_error (fun _ -> unavailable "기본 모델 순서를 확인할 수 없습니다.")
  in
  match Slots.of_resolved_lane order, Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
  | [], _, _ -> Error (unavailable "기본 모델 순서에 내부 작업을 받을 모델이 없습니다.")
  | _ :: _, None, _ | _ :: _, _, None -> Error (unavailable "모델 호출을 준비하고 있습니다.")
  | (_ :: _ as slots), Some net, Some clock ->
    let validate = decode ~count ~required_sources in
    let validate_http success =
      match validate (Exact.flow_success_output success).output with
      | Ok answer -> Exact.Accept answer
      | Error why -> Exact.Reject_and_advance why
    in
    (match
       Slots.walk
         ~codex_tools:`None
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
         ~validate_cli:validate
         ~before_cli_visit:(fun ~runtime_id:_ -> proceed ())
         ~on_failed:(fun ~failed ->
           log_failure failed;
           proceed ())
         ~on_advance:(fun ~failed:_ ~next:_ -> proceed ())
         slots
     with
     | Walk.Answered { value = Slots.Http_answered { slot_id; success }; _ } ->
       Ok (result slot_id success.accepted)
     | Walk.Answered { value = Slots.Cli_answered { runtime_id; accepted }; _ } ->
       Ok (result runtime_id accepted)
     | Walk.Stopped { slot; _ } ->
       Log.Server.warn "world observer model=%s dispatch stopped" (Slots.id slot);
       Error (unavailable "해설 요청이 중단되었습니다.")
     | Walk.Exhausted { standing; passed } ->
       log_terminal_failure passed;
       (match standing with
        | Walk.Every_slot_resting ->
          Error (unavailable "현재 해설을 맡을 모델이 모두 쉬고 있습니다.")
        | Walk.Not_every_slot_resting ->
          Error (unavailable "이 장면의 근거를 인용한 해설을 받지 못했습니다.")))
;;
