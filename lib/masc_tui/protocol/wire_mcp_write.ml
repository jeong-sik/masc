open Result.Syntax
open Json_decode_fields
open Wire_common

type 'a outcome = Recorded of 'a | Refused of string | Unconfirmed of string

let without_failure json =
  if has_field json "effect_disposition" || has_field json "error" || has_field json "error_code" || has_field json "failure_class"
     || (has_field json "ok" && required_bool_field json "ok" <> Ok true)
     || (has_field json "success" && required_bool_field json "success" <> Ok true)
  then Error "The write response contains conflicting results"
  else Ok ()

let read_text result =
  let* content = required_list_field result "content" in
  match content with
  | [part] ->
      let* () = require_string_value part "type" "text" in
      let* text = required_string_field part "text" in
      if String.trim text = "" then Error "Empty MCP result" else Ok text
  | [] | _ :: _ :: _ -> Error "Expected one MCP write result"

let matches text data =
  match data with
  | `String value -> String.equal text value
  | `Assoc _ ->
      (match parse_response_json text with
       | Ok parsed -> Yojson.Safe.equal parsed data
       | Error _ -> false)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ -> false

(* A pre-dispatch refusal can have a plain-language explanation and a
   separate structured diagnosis. A later failure can carry the same class. *)
let rejection_data ~call ~envelope ~result data =
  let proof row = require_string_value row "effect_disposition" "proven_pre_effect" = Ok () in
  let consistent row =
    (not (has_field row "status") || required_string_field row "status" = Ok "error")
    && (not (has_field row "ok") || required_bool_field row "ok" = Ok false)
    && (not (has_field row "success") || required_bool_field row "success" = Ok false)
    && (not (has_field row "effect_disposition") || proof row)
    && not (List.exists (has_field row)
         ["goal_at_recording"; "measurement"; "event_recordings"; "evidence_capture";
          "task_transition"; "claimed_task"; "task_ids"])
  in
  (* Older servers also called an uncertain commit a workflow rejection.
     Neither that classification nor a matching error message proves refusal. *)
  proof call &&
  List.for_all consistent [call; envelope; result; member "metadata" call; data]

let decode ~tool ~verify json =
  let* () = without_failure json in
  let* result = required_object_field json "result" in
  let* () =
    if has_field result "resultType" then require_string_value result "resultType" "complete"
    else Ok ()
  in
  let* failed = required_bool_field result "isError" in
  let* meta = required_object_field result "_meta" in
  let* call = required_object_field meta "com.github.yousleepwhen.masc/call" in
  let* () = require_string_value call "tool" tool in
  let* envelope = required_object_field call "envelope" in
  let* () = require_string_value envelope "kind" "tool_call" in
  let* () = require_string_value envelope "tool" tool in
  let* text = read_text result in
  if failed then
    let* () = require_string_value envelope "status" "error" in
    let* failure = required_string_field call "failure_class" in
    match failure with
    | "policy_rejection" | "workflow_rejection"
      when rejection_data ~call ~envelope ~result (member "structuredContent" result) -> Ok (Refused text)
    | _ -> Ok (Unconfirmed text)
  else
    let* () = without_failure result in
    let* () = without_failure call in
    let* () = without_failure envelope in
    let* () = require_string_value envelope "status" "ok" in
    let* data = required_member result "structuredContent" in
    if not (matches text data) then Error "MCP text and structured content disagree"
    else
      let* () = without_failure data in
      let* receipt = verify ~data ~metadata:(member "metadata" call) in
      Ok (Recorded receipt)
