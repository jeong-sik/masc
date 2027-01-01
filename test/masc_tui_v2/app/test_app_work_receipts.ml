open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Test_app_writes

let workspace : Wire_common.expected_workspace = { base_path = "/repo"; masc_root = "/repo/.masc" }
let initial () = Model.initial ~auth_session:Rbac.admin_session ()
let toast (model : Model.t) level =
  match model.toast with Some t -> t.level = level | None -> false

let packet req fields =
  let id = Yojson.Safe.Util.member "id" (Cmd.post_request_body req) in
  `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", `Assoc fields ]

let response ?(failed = `Bool false) ?(status = "ok") ?(extra = []) ?metadata ?disposition
    ?failure ?text req tool data =
  let optional key = function None -> [] | Some value -> [key, value] in
  let envelope = `Assoc ["tool", `String tool; "kind", `String "tool_call"; "status", `String status] in
  let call = `Assoc (["tool", `String tool; "envelope", envelope]
      @ optional "metadata" metadata @ optional "effect_disposition" disposition
      @ optional "failure_class" failure) in
  let rendered = match text, data with
    | Some s, _ | None, `String s -> s
    | None, _ -> Yojson.Safe.to_string data in
  packet req ([
    "_meta", `Assoc ["com.github.yousleepwhen.masc/call", call];
    "content", `List [`Assoc ["type", `String "text"; "text", `String rendered]];
    "isError", failed; "structuredContent", data
  ] @ extra)

let task_create =
  Cmd.Post_task_create {
    modal_submission_id = 7; creation_request_id = "new-7"; title = "Count"; priority = 3;
    description = None; goal_id = Some "stock"; completion_contract = []; required_evidence = [];
    expected_workspace = workspace }

let created ?(id = "new-7") ?(goal = "stock") ?(ws = workspace) () =
  `Assoc [ "ok", `Bool true; "task_id", `String "task-1"; "creation_request_id", `String id;
           "title", `String "Count"; "priority", `Int 3; "description", `String "";
           "goal_id", `String goal; "predecessor_task_id", `Null;
           "workspace", Wire_common.encode_expected_workspace ws ]

let not_created (reply, model, cmds) =
  Alcotest.(check bool) "unconfirmed write warns without another write" true
    (match reply with
     | Msg.Reply_task_create { result = Error (Msg.Decode_error _); _ } ->
         toast model Model.Toast_warning &&
         not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
     | _ -> false)

let creation () =
  with_writes @@ fun post ->
  let send = post (initial ()) task_create in
  let tool = "masc_add_task" in
  let data = created () in
  let reply, after, _ = send (response ~extra:["resultType", `String "complete"] task_create tool data) in
  Alcotest.(check bool) "the matching creation has its server ID" true
    (match reply with
     | Msg.Reply_task_create { modal_submission_id = 7; result = Ok (Wire_mcp_write.Recorded "task-1") } ->
         toast after Model.Toast_success
     | _ -> false);
  let refused ~failure data =
    response ~failed:(`Bool true) ~status:"error" ~failure
      ~disposition:(`String "proven_pre_effect") task_create tool data
  in
  let reply, after, _ = send (refused ~failure:(`String "workflow_rejection") (`String "goal closed")) in
  Alcotest.(check bool) "the server refused the operation" true
    (match reply with
     | Msg.Reply_task_create { result = Ok (Wire_mcp_write.Refused "goal closed"); _ } ->
         toast after Model.Toast_error
     | _ -> false);
  List.iter (fun body -> not_created (send body))
    [ packet task_create []; packet task_create ["isError", `Bool false; "content", `List []];
      response ~failed:(`String "false") task_create tool data;
      response ~extra:["error", `String "conflict"] task_create tool data;
      response ~status:"deferred" task_create tool data;
      response ~extra:["resultType", `String "input_required"] task_create tool data;
      response task_create "masc_transition" data;
      response ~text:"{}" task_create tool data;
      response task_create tool (created ~id:"earlier" ());
      response task_create tool (created ~goal:"other" ());
      response task_create tool (created ~ws:{ workspace with base_path = "/other" } ());
    ];
  List.iter (fun failure ->
    let reason = "backlog unavailable\nAuthorization: Bearer hidden-value" in
    let reply, model, cmds = send (refused ~failure:(`String failure) (`String reason)) in
    let safe detail = Text_util.contains_ci ~needle:"backlog unavailable" detail
      && not (Text_util.contains_ci ~needle:"hidden-value" detail) in
    Alcotest.(check bool) "an uncertain tool failure preserves only the safe diagnosis" true
      (match reply, model.toast, model.incidents.entries with
       | Msg.Reply_task_create { result = Ok (Wire_mcp_write.Unconfirmed _); _ },
         Some { level = Model.Toast_warning; message; _ }, { source = Health.Source_client_http; detail; _ } :: _ ->
           safe (Say.resolve Say.Lang_en message) && safe detail
           && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
       | _ -> false))
    ["runtime_failure"; "dependency_unavailable"];
  let reply, _, _ = send (response ~failed:(`Bool true) ~status:"error"
      ~failure:(`String "workflow_rejection") ~disposition:(`String "proven_post_effect")
      task_create tool (`String "event failed")) in
  Alcotest.(check bool) "a failure after the effect cannot imply refusal" true
    (match reply with
     | Msg.Reply_task_create { result = Ok (Wire_mcp_write.Unconfirmed _); _ } -> true
     | _ -> false);
  let reply, _, _ = send (refused ~failure:(`String "workflow_rejection") data) in
  Alcotest.(check bool) "a refusal with a creation receipt leaves the outcome unknown" true
    (match reply with
     | Msg.Reply_task_create { result = Ok (Wire_mcp_write.Unconfirmed _); _ } -> true
     | _ -> false)

let deferred () =
  with_writes ~status:202 @@ fun post ->
  not_created (post (initial ()) task_create (response task_create "masc_add_task" (created ())))

let transition () =
  with_writes @@ fun post ->
  let send ?(task = "task-1") ?(action = "start") ?(noop = false)
      ?(requested = Wire_tasks.Task_start) data =
    let req = Cmd.Post_task_transition {
      modal_submission_id = 8; task_id = "task-1"; action = requested; notes = Some "note:1";
      expected_workspace = workspace } in
    let metadata = `Assoc ["task_transition", `Assoc [
      "workspace", Wire_common.encode_expected_workspace workspace; "task_id", `String task;
      "action", `String action; "noop", `Bool noop ]] in
    let reply, after, _ = post (initial ()) req (response ~metadata req "masc_transition" data) in
    match reply with
    | Msg.Reply_task_transition { modal_submission_id = 8; task_id = "task-1"; result } ->
        result, after
    | _ -> Alcotest.fail "wrong transition reply"
  in
  let check expected level (result, after) =
    Alcotest.(check bool) "transition receipt matches the intended change" true
      (result = Ok (Wire_mcp_write.Recorded expected) && toast after level) in
  let invalid (result, after) =
    Alcotest.(check bool) "conflicting transition cannot report success" true
      (Result.is_error result && toast after Model.Toast_warning) in
  let req = Cmd.Post_task_transition {
      modal_submission_id = 8; task_id = "task-1"; action = Wire_tasks.Task_start;
      notes = None; expected_workspace = workspace } in
  let failed ?disposition data =
    let body = response ~failed:(`Bool true) ~status:"error" ~failure:(`String "workflow_rejection")
        ?disposition req "masc_transition" data in
    let answer, model, cmds = post (initial ()) req body in
    Alcotest.(check bool) "a failed call does not send a second transition" false
      (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds);
    match answer with
    | Msg.Reply_task_transition { result = Ok outcome; _ } -> outcome, model
    | _ -> Alcotest.fail "expected a decoded transition failure"
  in
  let explanation = `String "transition could not finish" in
  List.iter (fun (outcome, model) ->
    Alcotest.(check bool) "without proof of refusal the task may have moved" true
      (match outcome with
       | Wire_mcp_write.Unconfirmed _ -> toast model Model.Toast_warning
       | Wire_mcp_write.Recorded _ | Wire_mcp_write.Refused _ -> false))
    [ failed explanation; failed ~disposition:(`String "proven_post_effect") explanation;
      failed (`Assoc ["status", `String "error"; "error_code", `String "conflict"]);
      failed ~disposition:(`String "proven_pre_effect")
        (`Assoc ["effect_disposition", `String "proven_post_effect"]) ];
  let refused, model = failed ~disposition:(`String "proven_pre_effect") explanation in
  Alcotest.(check bool) "the same explanation with a pre-write refusal" true
    (match refused with
     | Wire_mcp_write.Refused _ -> toast model Model.Toast_error
     | Wire_mcp_write.Recorded _ | Wire_mcp_write.Unconfirmed _ -> false);
  let message = `String "server message" in
  check Wire_task_write.Changed Model.Toast_success (send message);
  check Wire_task_write.Unchanged Model.Toast_info (send ~noop:true message);
  invalid (send ~task:"task-2" message);
  invalid (send ~action:"claim" message);
  let submit = send ~action:"submit_for_verification" ~requested:Wire_tasks.Task_submit_for_verification in
  let evidence id = `Assoc ["result", message; "evidence_capture",
      `Assoc ["task_id", `String id; "verification_id", `String "v1"]] in
  check Wire_task_write.Changed Model.Toast_success (submit (evidence "task-1"));
  invalid (submit (evidence "task-2"));
  invalid (submit message)

let goal () =
  with_writes @@ fun post ->
  let measure = Result.get_ok (Wire_goals.parse_goal_measure_input ~kind:"done_when" ~spec:"stock entered") in
  let save due_date = Cmd.Post_goal_upsert {
    modal_submission_id = 9; id = Some "stock"; title = "Count"; measure = Some measure;
    procedure = "count boxes"; priority = Some 1; due_date; expected_workspace = workspace } in
  let send ?(goal_id = "stock") ?(priority = 1) ?(due_date = Wire_goals.Keep_due_date) ?(saved_date = `Null) events =
    let req = save due_date in
    let data = `Assoc [ "status", `String "ok"; "action", `String "updated";
      "goal_id", `String goal_id; "event_recordings", `List events;
      "goal", `Assoc [ "id", `String goal_id; "criterion_revision", `String "r2";
        "title", `String "Count"; "measure", Goal_measure.to_yojson measure;
        "procedure", `String "count boxes"; "priority", `Int priority; "due_date", saved_date ] ] in
    let reply, after, _ = post (initial ()) req (response req "masc_goal_upsert" data) in
    match reply with
    | Msg.Reply_goal_upsert { modal_submission_id = 9; id = Some "stock"; result } -> result, after
    | _ -> Alcotest.fail "wrong goal save reply"
  in
  let event fields = `Assoc (["event_id", `String "e1"; "event_type", `String "goal_updated"] @ fields) in
  let recorded = event ["status", `String "recorded"] in
  let deferred = event ["status", `String "failed"; "durable_retry", `Bool true; "error", `String "busy"] in
  let saved level events (result, after) =
    Alcotest.(check bool) "Goal commitment is separate from event recording" true
      (result = Ok (Wire_mcp_write.Recorded { Wire_goal_save.goal_id = "stock"; events })
       && toast after level) in
  saved Model.Toast_success Wire_goal_save.Recorded (send [recorded]);
  saved Model.Toast_warning Wire_goal_save.Deferred (send [deferred]);
  saved Model.Toast_warning Wire_goal_save.Unknown (send []);
  saved Model.Toast_warning Wire_goal_save.Unknown (send [recorded; recorded]);
  let date = `String "2027-01-31" in
  saved Model.Toast_success Wire_goal_save.Recorded (send ~saved_date:date [recorded]);
  saved Model.Toast_success Wire_goal_save.Recorded (send ~due_date:Wire_goals.Clear_due_date [recorded]);
  List.iter (fun (result, after) ->
    Alcotest.(check bool) "wrong target or changed field cannot confirm this save" true
      (Result.is_error result && toast after Model.Toast_warning))
    [send ~goal_id:"other" [recorded]; send ~priority:2 [recorded];
     send ~due_date:Wire_goals.Clear_due_date ~saved_date:date [recorded];
     send ~due_date:(Wire_goals.Set_due_date "2027-02-28") ~saved_date:date [recorded]]

let suites =
  [ "work_receipts",
    [ Alcotest.test_case "MCP creation checks the workspace, request and terminal result" `Quick creation;
      Alcotest.test_case "HTTP 202 cannot confirm a Task" `Quick deferred;
      Alcotest.test_case "Task changes and verification submissions require their typed receipts" `Quick transition;
      Alcotest.test_case "Goal saves distinguish queued and unconfirmed events" `Quick goal ] ]
