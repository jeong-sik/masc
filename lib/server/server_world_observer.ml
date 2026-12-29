module Fields = Json_decode_fields
module Refusal = Server_refusal
module Slots = Exact_lane_slots
module Walk = Exact_lane_walk
module Exact = Agent_core.Exact_output

open Result.Syntax

(* The client sends a small selection from the same reads it draws. A position
   is local to this question. Neither the client nor the model can turn one
   into a read of another record. *)
type mode = Observe | Imagine

type question =
  { message : string
  ; count : int
  ; focus : int option
  }

let mask text = Secret_key_name.mask_read_text ~redact:Prose_text_mask.redact text

let nonblank json name =
  let* value = Fields.required_string_field json name in
  if String.equal (String.trim value) ""
  then Error (name ^ " must not be blank")
  else Ok (mask value)
;;

let excerpt json =
  let* _ = Fields.object_fields ~context:"excerpt" ~required:[ "kind"; "text" ] json in
  let* kind = Fields.required_string_field json "kind" in
  match kind with
  | "turn" | "task" | "goal" | "memory" | "board" | "candle" ->
    let+ text = nonblank json "text" in
    kind, text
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
  let* rows = Fields.required_list_field json "evidence" in
  let* rows = Fields.decode_list "evidence" excerpt rows in
  let count = List.length rows in
  if count = 0 || Option.exists (fun n -> n < 1 || n > count) focus
  then Error "the scene needs evidence and its focus must be in that evidence"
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
        ; "evidence", `List (List.mapi numbered rows)
        ]
      |> Yojson.Safe.to_string
    in
    { message; count; focus })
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

let decode ~count ~focus json =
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
     || Option.exists (fun n -> not (List.mem n sources)) focus
  then Error "expected distinct sources including the selected record"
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

let answer ~base_path body =
  let* { message; count; focus } =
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
    let validate = decode ~count ~focus in
    let validate_http success =
      match validate (Exact.flow_success_output success).output with
      | Ok answer -> Exact.Accept answer
      | Error why -> Exact.Reject_and_advance why
    in
    (match
       Slots.walk
         ~runner:(Keeper_lane_cli_oneshot.isolated_runner ~base_dir:base_path)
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
         ~on_failed:(fun ~failed:_ -> proceed ())
         ~on_advance:(fun ~failed:_ ~next:_ -> proceed ())
         slots
     with
     | Walk.Answered { value = Slots.Http_answered { slot_id; success }; _ } ->
       Ok (result slot_id success.accepted)
     | Walk.Answered { value = Slots.Cli_answered { runtime_id; accepted }; _ } ->
       Ok (result runtime_id accepted)
     | Walk.Exhausted { standing = Walk.Every_slot_resting; _ } ->
       Error (unavailable "현재 해설을 맡을 모델이 모두 쉬고 있습니다.")
     | Walk.Exhausted { standing = Walk.Not_every_slot_resting; _ } | Walk.Stopped _ ->
       Error (unavailable "이 장면의 근거를 인용한 해설을 받지 못했습니다."))
;;
