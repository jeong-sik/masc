open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_asks_path ?keeper ?(include_resolved = false) () =
  Keeper_asks_graphql_query.get_path ~keeper ~include_resolved

let keeper_ask_answer_path = "/api/v1/keepers/ask-answer"
let keeper_tool_approvals_path = Keeper_tool_approvals_graphql_query.get_path
let keeper_tool_approval_path = "/api/v1/keepers/tool-approval"

type ask_mode =
  | Ask_single
  | Ask_multi

type ask_choice = {
  choice_id : string;
  label : string;
  description : string option;
}

type ask_question = {
  question_id : string;
  header : string;
  prompt : string;
  mode : ask_mode;
  allow_free_text : bool;
  free_text_hint : string option;
  choices : ask_choice list;
}

type ask_resolution =
  | Ask_open
  | Ask_answered of { answered_at : float; question_ids : string list }
  | Ask_withdrawn of { reason : string; withdrawn_at : float }

type ask_row = {
  ask_id : string;
  keeper : string;
  asked_at : float;
  context : string option;
  questions : ask_question list;
  resolution : ask_resolution;
  viewer_can_answer : bool;
}

type ask_response =
  | Ask_chose of string list
  | Ask_wrote of string
  | Ask_skipped

type held_tool_approval = {
  approval_id : string;
  tool_call_id : string;
  keeper : string;
  tool : string;
  args_preview : string;
  question : string;
  because : string option;
  asked_at : float;
  timeout_sec : float option;
  viewer_can_answer : bool;
}

type tool_approval_decision =
  | Tool_approve
  | Tool_deny

let decode_ask_choice json =
  let* choice_id = required_nonblank_string json "choice_id" in
  let* label = required_nonblank_string json "label" in
  let* description = optional_nonblank_string json "description" in
  Ok { choice_id; label; description }

let ask_mode_of_string = function
  | "single" -> Some Ask_single
  | "multi" -> Some Ask_multi
  | _ -> None

let decode_ask_question json =
  let* question_id = required_nonblank_string json "question_id" in
  let* header = required_string_field json "header" in
  let* prompt = required_nonblank_string json "prompt" in
  let* mode = decode_enum ~field:"mode" ask_mode_of_string json in
  let* allow_free_text, free_text_hint =
    match member "free_text" json with
    | `Null -> Ok (false, None)
    | `Assoc _ as ft ->
        let* allowed = required_bool_field ft "allowed" in
        let* hint = optional_nonblank_string ft "hint" in
        Ok (allowed, hint)
    | bad -> field_type_error "free_text" "an object or null" bad
  in
  let* choice_items = optional_list_field json "choices" in
  let* choices = decode_list "choices" decode_ask_choice choice_items in
  Ok
    {
      question_id;
      header;
      prompt;
      mode;
      allow_free_text;
      free_text_hint;
      choices;
    }

let decode_ask_resolution json =
  let* state = required_nonblank_string json "state" in
  match state with
  | "open" -> Ok Ask_open
  | "answered" ->
      let* answered_at = required_finite_float json "answered_at" in
      let* question_ids = required_string_list json "answered_question_ids" in
      Ok (Ask_answered { answered_at; question_ids })
  | "withdrawn" ->
      let* reason = required_string_field json "reason" in
      let* withdrawn_at = required_finite_float json "withdrawn_at" in
      Ok (Ask_withdrawn { reason; withdrawn_at })
  | other -> Error (Printf.sprintf "unknown ask resolution state %S" other)

let distinct_by field key rows =
  let seen = Hashtbl.create ~random:true 8 in
  let rec visit index = function
    | [] -> Ok ()
    | row :: rest ->
        let id = key row in
        (match Hashtbl.find_opt seen id with
        | Some earlier ->
            Error (Printf.sprintf "duplicate %s at indices %d and %d" field earlier index)
        | None ->
            Hashtbl.add seen id index;
            visit (index + 1) rest)
  in
  visit 0 rows

(* Provider call IDs and journal keys are opaque. Only use trimming to
   detect a missing identifier, never to select another request. *)
let opaque_id field raw =
  if String.equal (String.trim raw) "" then Error (field ^ " must be nonblank")
  else Ok raw

let decision_target field raw =
  if String.equal raw "" || not (String.equal raw (String.trim raw)) then
    Error (field ^ " must be nonblank and unpadded")
  else Ok raw

let decode_graphql_ask_choice (c : Keeper_asks_graphql_t.keeper_ask_choice) =
  let* choice_id =
    opaque_id "keeperAsks.asks[].questions[].choices[].choiceId"
      c.choice_id
  in
  let* label =
    Wire_schedules.sched_nonblank ~field:"keeperAsks.asks[].questions[].choices[].label"
      c.label
  in
  Ok { choice_id; label; description = nonblank_opt_str c.description }

let decode_graphql_ask_question (q : Keeper_asks_graphql_t.keeper_ask_question) =
  let* question_id =
    opaque_id "keeperAsks.asks[].questions[].questionId"
      q.question_id
  in
  let* _ =
    Wire_schedules.sched_nonblank ~field:"keeperAsks.asks[].questions[].header" q.header
  in
  let* prompt =
    Wire_schedules.sched_nonblank ~field:"keeperAsks.asks[].questions[].prompt" q.prompt
  in
  let mode =
    match q.mode with
    | Keeper_asks_graphql_t.Mode_single -> Ask_single
    | Keeper_asks_graphql_t.Mode_multi -> Ask_multi
  in
  let* choices =
    decode_list "keeperAsks.asks[].questions[].choices" decode_graphql_ask_choice
      q.choices
  in
  let* () = distinct_by "choiceId" (fun (c : ask_choice) -> c.choice_id) choices in
  let* () =
    if List.is_empty choices && not q.free_text.allowed then
      Error "Keeper question has neither choices nor a text answer"
    else Ok ()
  in
  Ok
    {
      question_id;
      header = q.header;
      prompt;
      mode;
      allow_free_text = q.free_text.allowed;
      free_text_hint = nonblank_opt_str q.free_text.hint;
      choices;
    }

let decode_graphql_ask_resolution = function
  | Keeper_asks_graphql_t.KeeperAskOpen { is_open = true } -> Ok Ask_open
  | Keeper_asks_graphql_t.KeeperAskOpen { is_open = false } ->
      Error "keeperAsks: KeeperAskOpen requires open=true"
  | Keeper_asks_graphql_t.KeeperAskAnswered
      { answered_at; answered_question_ids } ->
      let* answered_at =
        Wire_schedules.sched_finite_float ~field:"keeperAsks.asks[].resolution.answeredAt"
          answered_at
      in
      Ok (Ask_answered { answered_at; question_ids = answered_question_ids })
  | Keeper_asks_graphql_t.KeeperAskWithdrawn { reason; withdrawn_at } ->
      let* withdrawn_at =
        Wire_schedules.sched_finite_float ~field:"keeperAsks.asks[].resolution.withdrawnAt"
          withdrawn_at
      in
      Ok (Ask_withdrawn { reason; withdrawn_at })

let decode_graphql_ask_row (row : Keeper_asks_graphql_t.keeper_ask) =
  let* ask_id = opaque_id "keeperAsks.asks[].askId" row.ask_id in
  let* keeper = decision_target "keeperAsks.asks[].keeperName" row.keeper in
  let* asked_at =
    Wire_schedules.sched_finite_float ~field:"keeperAsks.asks[].askedAt" row.asked_at
  in
  let* questions =
    decode_list "keeperAsks.asks[].questions" decode_graphql_ask_question
      row.questions
  in
  let* () =
    if List.is_empty questions then Error "Keeper ask has no questions"
    else distinct_by "questionId" (fun (q : ask_question) -> q.question_id) questions
  in
  let* resolution = decode_graphql_ask_resolution row.resolution in
  let* () =
    match resolution with
    | Ask_open | Ask_withdrawn _ -> Ok ()
    | Ask_answered { question_ids; answered_at = _ } ->
        let expected = List.map (fun (q : ask_question) -> q.question_id) questions in
        if List.equal String.equal (List.sort String.compare expected)
             (List.sort String.compare question_ids) then Ok ()
        else Error "Keeper answer does not match its questions"
  in
  Ok
    {
      ask_id;
      keeper;
      asked_at;
      context = nonblank_opt_str row.context;
      questions;
      resolution;
      viewer_can_answer = row.viewer_can_answer;
    }

let decode_asks_snapshot json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_asks_graphql_t.query_root) =
    try
      Ok
        (Keeper_asks_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperAsks GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperAsks GraphQL JSON error: " ^ msg)
  in
  match root.Keeper_asks_graphql_t.keeper_asks with
  | Keeper_asks_graphql_t.KeeperAsksList { asks } ->
      let* rows = decode_list "keeperAsks.asks" decode_graphql_ask_row asks in
      let* () = distinct_by "Keeper ask" (fun (r : ask_row) -> r.keeper, r.ask_id) rows in
      Ok rows
  | Keeper_asks_graphql_t.KeeperAsksNotFound { keeper_name = _; detail } ->
      Error detail
  | Keeper_asks_graphql_t.KeeperAsksUnavailable { detail } -> Error detail

let require_approval_seconds ~non_negative field f =
  if not (Float.is_finite f) then
    Error (Printf.sprintf "keeperToolApprovals[].%s must be finite" field)
  else if non_negative && f < 0.0 then
    Error (Printf.sprintf "keeperToolApprovals[].%s must be non-negative" field)
  else Ok f

let decode_tool_approval_row
    (row : Keeper_tool_approvals_graphql_t.keeper_tool_approval) =
  let* approval_id = decision_target "keeperToolApprovals[].approvalId" row.approval_id in
  let* tool_call_id = opaque_id "keeperToolApprovals[].toolCallId" row.tool_call_id in
  let* keeper = decision_target "keeperToolApprovals[].keeper" row.keeper in
  let* tool = opaque_id "keeperToolApprovals[].tool" row.tool in
  let* asked_at = require_approval_seconds ~non_negative:false "askedAt" row.asked_at in
  let* timeout_sec =
    match row.timeout_sec with
    | None -> Ok None
    | Some secs ->
      Result.map Option.some
        (require_approval_seconds ~non_negative:true "timeoutSec" secs)
  in
  Ok
    {
      approval_id;
      tool_call_id;
      keeper;
      tool;
      args_preview = row.args;
      question = row.question;
      because = nonblank_opt_str (Some row.because);
      asked_at;
      timeout_sec;
      viewer_can_answer = row.viewer_can_answer;
    }

let decode_tool_approvals json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_approvals_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_approvals_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperToolApprovals GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperToolApprovals GraphQL JSON error: " ^ msg)
  in
  let* rows =
    decode_list "keeperToolApprovals" decode_tool_approval_row
      root.Keeper_tool_approvals_graphql_t.keeper_tool_approvals
  in
  let* () =
    distinct_by "Keeper tool call"
      (fun (r : held_tool_approval) -> r.keeper, r.tool_call_id) rows
  in
  Ok rows

let decode_ask_response response =
  let* kind = required_string_field response "kind" in
  match kind with
  | "chose" ->
      let* choices = required_string_list response "choice_ids" in
      Ok (Ask_chose choices)
  | "wrote" ->
      let* text = required_string_field response "text" in
      Ok (Ask_wrote text)
  | "skipped" -> Ok Ask_skipped
  | other -> Error ("Unknown answer kind: " ^ other)

let decode_ask_answers json =
  let* items = match json with
    | `List items -> Ok items
    | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ ->
        Error "answers: expected array"
  in
  let decode_answer item =
    let* question_id = required_string_field item "question_id" in
    let* response = required_object_field item "response" in
    let* value = decode_ask_response response in
    Ok (question_id, value)
  in
  decode_list "answers" decode_answer items

let encode_ask_response = function
  | Ask_chose choice_ids ->
      `Assoc
        [
          ("kind", `String "chose");
          ("choice_ids", `List (List.map (fun c -> `String c) choice_ids));
        ]
  | Ask_wrote text ->
      `Assoc [ ("kind", `String "wrote"); ("text", `String text) ]
  | Ask_skipped -> `Assoc [ ("kind", `String "skipped") ]

let workspace_field = function
  | None -> []
  | Some ws -> [ "expected_workspace", encode_expected_workspace ws ]

let encode_ask_answer ~keeper ~ask_id ?session_id ?expected_workspace ~answers () =
  let session_field =
    match session_id with
    | None -> []
    | Some sid -> [ ("session_id", `String sid) ]
  in
  `Assoc
    ([
       ("name", `String keeper);
       ("ask_id", `String ask_id);
       ( "answers"
       , `List
           (List.map
              (fun (question_id, response) ->
                `Assoc
                  [
                    ("question_id", `String question_id);
                    ("response", encode_ask_response response);
                  ])
              answers) );
     ]
    @ session_field @ workspace_field expected_workspace)

(* Both routes answer with a direct object. The expected actor is local:
   only the server derives the actor from the presented credential. *)
let check_decision ~keeper ~expected_actor ~expected_workspace json =
  let* () = validate_response_json json in
  let* () = require_string_value json "keeper" keeper in
  let* () = require_string_value json "actor" expected_actor in
  let negative key = has_field json key && required_bool_field json key <> Ok true in
  if negative "ok" || negative "success" || has_field json "error" || has_field json "error_code"
     || has_field json "state"
  then Error "The decision receipt also carries a refusal or unknown state."
  else
    match (expected_workspace : expected_workspace option) with
    | None -> Ok ()
    | Some expected ->
        let* workspace = required_object_field json "workspace" in
        let* () = require_string_value workspace "base_path" expected.base_path in
        require_string_value workspace "masc_root" expected.masc_root

let decode_ask_recorded ~keeper ~expected_actor ~expected_workspace ~ask_id ~question_ids body =
  let* () = check_decision ~keeper ~expected_actor ~expected_workspace body in
  let* () = require_string_value body "ask_id" ask_id in
  let* recorded = required_bool_field body "recorded" in
  let* count = required_nonnegative_int_field body "answer_count" in
  let* remaining = required_nullable_int_field body "open_remaining" in
  let* received = required_string_list body "answered_question_ids" in
  let sent = List.sort_uniq String.compare question_ids in
  if recorded && not (Option.exists (fun n -> n < 0) remaining)
     && count > 0 && Int.equal count (List.length sent) && Int.equal count (List.length question_ids)
     && List.for_all (fun id -> not (String.equal (String.trim id) "")) sent
     && List.equal String.equal sent (List.sort String.compare received)
  then Ok ()
  else Error "The answer receipt does not confirm this submission. Check the current question."

let tool_decision = function Tool_approve -> "approve" | Tool_deny -> "deny"

let encode_tool_approval_decision ~keeper ~tool_call_id ~approval_id ~decision
    ?expected_workspace () =
  let decision_str = tool_decision decision in
  `Assoc
    ([
       ("name", `String keeper);
       ("tool_call_id", `String tool_call_id);
       ("approval_id", `String approval_id);
       ("decision", `String decision_str);
     ]
    @ workspace_field expected_workspace)

(* The tool-approval route answers 200 with [settled] and [remembered]
   (server_routes_http_keeper_control.ml). [remembered] is only read when
   [settled] is false, so the server never sends both as true. *)
type tool_approval_outcome =
  | Tool_approval_settled
  | Tool_approval_remembered
  | Tool_approval_no_waiting_call

let decode_tool_approval_outcome ~keeper ~expected_actor ~expected_workspace
    ~tool_call_id ~approval_id ~decision json =
  let* () = check_decision ~keeper ~expected_actor ~expected_workspace json in
  let* () = require_string_value json "tool_call_id" tool_call_id in
  let* () = require_string_value json "approval_id" approval_id in
  let* () = require_string_value json "decision" (tool_decision decision) in
  let* settled = required_bool_field json "settled" in
  let* remembered = required_bool_field json "remembered" in
  match (settled, remembered) with
  | true, false -> Ok Tool_approval_settled
  | false, true -> Ok Tool_approval_remembered
  | false, false -> Ok Tool_approval_no_waiting_call
  | true, true -> Error "tool approval answer is both settled and remembered"
