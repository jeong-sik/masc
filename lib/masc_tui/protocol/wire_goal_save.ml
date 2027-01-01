open Result.Syntax
open Json_decode_fields
open Wire_common

type events = Recorded | Deferred | Unknown
type receipt = { goal_id : string; events : events }

let delivery ~action data =
  let seen = Hashtbl.create 3 in
  let rec check first state = function
    | [] -> if first then Unknown else state
    | row :: rest ->
        (match required_nonblank_string row "event_id", required_nonblank_string row "event_type" with
         | Ok id, Ok kind when not (Hashtbl.mem seen id)
                              && (not first || String.equal kind ("goal_" ^ action)) ->
             Hashtbl.add seen id ();
             (match required_string_field row "status" with
              | Ok "recorded" when not (has_field row "error" || has_field row "durable_retry") ->
                  check false state rest
              | Ok "failed" when required_bool_field row "durable_retry" = Ok true
                               && Result.is_ok (required_nonblank_string row "error") ->
                  check false Deferred rest
              | Ok _ | Error _ -> Unknown)
         | (Error _ | Ok _), (Error _ | Ok _) -> Unknown)
  in
  match required_list_field data "event_recordings" with
  | Ok rows -> check true Recorded rows
  | Error _ -> Unknown

let decode ~id ~title ~measure ~procedure ~priority ~due_date =
  Wire_mcp_write.decode ~tool:"masc_goal_upsert" ~verify:(fun ~data ~metadata:_ ->
    let action = if Option.is_some id then "updated" else "created" in
    let* () = require_string_value data "status" "ok" in
    let* () = require_string_value data "action" action in
    let* goal_id = required_nonblank_string data "goal_id" in
    let* () = require_string_value data "goal_id" (Option.value id ~default:goal_id) in
    let* goal = required_object_field data "goal" in
    let* () = require_string_value goal "id" goal_id in
    let* _ = required_nonblank_string goal "criterion_revision" in
    let* () = require_string_value goal "title" (String.trim title) in
    let* () = require_string_value goal "procedure" (String.trim procedure) in
    let* actual_priority = required_int_field goal "priority" in
    let* actual_date = required_nullable_string_field goal "due_date" in
    let* encoded = required_object_field goal "measure" in
    let* actual_measure = Goal_measure.of_yojson encoded in
    if actual_priority < 1 || actual_priority > 5
       || Option.exists (fun p -> p <> actual_priority) priority
       || ((Option.is_none id || Option.is_some due_date)
           && not (Option.equal String.equal actual_date (Option.map String.trim due_date)))
       || Option.exists (fun m -> not (Goal_measure.equal actual_measure m)) measure
    then Error "The saved Goal does not match the submitted fields"
    else Ok { goal_id; events = delivery ~action data })
