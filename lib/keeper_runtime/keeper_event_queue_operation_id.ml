module Law = Keeper_queue_operation_laws

let turn_prefix = "turn-attempt-terminal:"
let schedule_prefix keeper_name = "schedule-cancel:" ^ keeper_name ^ ":"

let turn ~admitted_revision ~source_ref =
  Printf.sprintf "%s%Ld:%s" turn_prefix admitted_revision source_ref

let schedule ~keeper_name ~admitted_revision ~source_ref =
  Printf.sprintf "%s%s:%Ld" (schedule_prefix keeper_name) source_ref admitted_revision

let transition action operator_operation_id =
  let prefix = match action with
    | Law.Cancel -> "pending-cancel:"
    | Transfer -> "pending-transfer:"
    | Acknowledge -> "pending-source-terminal-ack:"
  in
  prefix ^ operator_operation_id

let canonical reference revision =
  String.length reference = 64
  && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) reference
  && match Int64.of_string_opt revision with
     | Some n -> Int64.compare n 0L >= 0 && String.equal (Int64.to_string n) revision
     | None -> false

(* Reserve precisely the two encoder images for this Keeper. A note that
   happens to start with the same words is still a valid operator id. *)
let issuer ~keeper_name id =
  let parts prefix =
    let start = String.length prefix in
    String.sub id start (String.length id - start) |> String.split_on_char ':'
  in
  if String.starts_with ~prefix:turn_prefix id then
    match parts turn_prefix with
    | [revision; reference] when canonical reference revision -> Law.Turn
    | _ -> Operator
  else
    let prefix = schedule_prefix keeper_name in
    if String.starts_with ~prefix id then
      match parts prefix with
      | [reference; revision] when canonical reference revision -> Law.Scheduled
      | _ -> Operator
    else Operator

let available ~keeper_name ~operator_operation_id ~evicted_transition_ids =
  let retired =
    List.exists (fun action ->
      List.mem (transition action operator_operation_id) evicted_transition_ids)
      [Law.Cancel; Transfer; Acknowledge]
  in
  Law.available (issuer ~keeper_name operator_operation_id) retired
