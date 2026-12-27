open Result.Syntax
open Json_decode_fields
open Wire_common

type request = {
  goal_id : string;
  criterion_revision : string;
  observed_value : string;
  evidence : string;
  expected_workspace : expected_workspace;
}

let make ~goal_id ~criterion_revision ~observed_value ~evidence ~expected_workspace =
  let* goal_id = required_text ~what:"goal_id" goal_id in
  let* criterion_revision = required_text ~what:"criterion_revision" criterion_revision in
  let* observed_value = required_text ~what:"observed_value" (String.trim observed_value) in
  let* evidence = required_text ~what:"evidence" (String.trim evidence) in
  Ok { goal_id; criterion_revision; observed_value; evidence; expected_workspace }

let tool_name = "masc_goal_measure"

let body r =
  let arguments =
    `Assoc
      [ "goal_id", `String r.goal_id
      ; "criterion_revision", `String r.criterion_revision
      ; "observed_value", `String r.observed_value
      ; "evidence", `String r.evidence
      ; "expected_workspace", encode_expected_workspace r.expected_workspace
      ]
  in
  Wire_mcp_tools.encode_mcp_tools_call_body
    ~id:(`String "tui-goal-measure") ~tool_name ~arguments

let expect json field expected =
  let* value = required_string_field json field in
  if String.equal value expected then Ok ()
  else Error ("Goal measurement receipt does not match " ^ field)

(* Recording an observation never requests a phase change. Another writer
   may change the phase without replacing this criterion. *)
let decode r json =
  let* answer = Wire_goals.decode_mcp_tool_call_ack json in
  match answer with
  | Refused _ -> Ok answer
  | Accepted ->
      let* result = required_object_field json "result" in
      let* failed = required_bool_field result "isError" in
      if failed then Error "Conflicting MCP result"
      else
        let* receipt = required_object_field result "structuredContent" in
        let* () = expect receipt "status" "ok" in
        let* () = expect receipt "measurement_status" "reported_only" in
        let* () = expect receipt "completion_effect" "unchanged" in
        let* goal = required_object_field receipt "goal_at_recording" in
        let* () = expect goal "id" r.goal_id in
        let* () = expect goal "criterion_revision" r.criterion_revision in
        let* row = required_object_field receipt "measurement" in
        let* () = expect row "goal_id" r.goal_id in
        let* () = expect row "criterion_revision" r.criterion_revision in
        let* () = expect row "observed_value" r.observed_value in
        let* () = expect row "evidence" r.evidence in
        let* _ = required_nonblank_string row "id" in
        let* _ = required_nonblank_string row "actor" in
        let* _ = required_nonblank_string row "recorded_at" in
        Ok answer
