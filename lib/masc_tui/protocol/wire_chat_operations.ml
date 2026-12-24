open Json_decode_fields
open Wire_common
open Result.Syntax

type chat_operation = {
  id : Keeper_chat_operation.Operation_id.t;
  sequence : int64;
  state : Keeper_chat_operation.State_name.t;
  message : string option;
  failure_detail : string option;
  batch_execution_id : Keeper_chat_operation.Operation_id.t option;
}

let chat_operations_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/chat/operations" (percent_encode keeper)

let chat_queue_path ~keeper ~after =
  chat_operations_path ~keeper ^ "?state=queued" ^
  (match after with None -> "" | Some seq -> "&after_sequence=" ^ Int64.to_string seq)

let chat_operation_path ~keeper ~operation_id =
  chat_operations_path ~keeper ^ "/" ^ percent_encode operation_id

let operation_state json =
  let* raw = required_string_field json "state" in
  Keeper_chat_operation.State_name.of_wire raw

let is_absent_operation_error ~keeper ~operation_id ~status ~body =
  if status <> 404 then false
  else match Keeper_chat_operation.Operation_id.of_string operation_id with
    | Error _ -> false
    | Ok operation_id ->
        (match Yojson.Safe.from_string body with
         | json -> Keeper_chat_operation_read.confirms_absence { keeper_name = keeper; operation_id } json
         | exception Yojson.Json_error _ -> false)

let decode_chat_operation json =
  let* raw_id = required_string_field json "operation_id" in
  let* id = Keeper_chat_operation.Operation_id.of_string raw_id in
  let* raw = required_string_field json "sequence" in
  let* sequence =
    match Int64.of_string_opt raw with
    | Some seq when seq >= 0L -> Ok seq
    | Some _ | None -> Error "invalid chat operation sequence"
  in
  let* state = operation_state json in
  let* input = optional_object_field json "input" in
  let* message = match input with
    | Some value -> optional_string_field value "message"
    | None -> Ok None
  in
  let* failure_detail =
    match state with
    | Keeper_chat_operation.State_name.Failed ->
        Result.map Option.some (required_nonblank_string json "failure_detail")
    | Queued | Running | Succeeded | Cancelled -> Ok None
  in
  let* batch_id = optional_nonblank_string json "batch_execution_id" in
  let* batch_execution_id =
    match batch_id with
    | None -> Ok None
    | Some id -> Result.map Option.some (Keeper_chat_operation.Operation_id.of_string id)
  in
  Ok { id; sequence; state; message; failure_detail; batch_execution_id }

let decode_chat_queue ~after json =
  let* state = operation_state json in
  let* rows = required_list_field json "operations" in
  let* rows = decode_list "queued operations" decode_chat_operation rows in
  let rec valid_page after = function
    | [] -> true
    | row :: rest ->
        row.state = Keeper_chat_operation.State_name.Queued
        && Option.fold ~none:true ~some:(fun prev -> row.sequence > prev) after
        && valid_page (Some row.sequence) rest
  in
  if state = Keeper_chat_operation.State_name.Queued && valid_page after rows then Ok rows
  else Error "invalid queued operations page"

type running_chat_batch = {
  execution_id : Keeper_chat_operation.Operation_id.t;
  member_count : int;
}

let decode_running_chat_batch json =
  let* batch = optional_object_field json "running_batch" in
  match batch with
  | None -> Ok None
  | Some batch ->
      let* id = required_nonblank_string batch "execution_id" in
      let* execution_id = Keeper_chat_operation.Operation_id.of_string id in
      let* member_count = required_int_field batch "member_count" in
      if member_count < 2 then Error "running batch must include at least two inputs"
      else Ok (Some { execution_id; member_count })

let operation_run_prefix = "keeper-operation-run-"

let operation_id_of_run_id raw =
  let trimmed = String.trim raw in
  if String.starts_with ~prefix:operation_run_prefix trimmed then
    let plen = String.length operation_run_prefix in
    let rest =
      String.trim (String.sub trimmed plen (String.length trimmed - plen))
    in
    if String.equal rest "" then None else Some rest
  else None
