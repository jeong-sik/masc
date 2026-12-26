module Law = Keeper_queue_operation_laws

let is_storable id =
  (not (String.equal (String.trim id) ""))
  && String.equal id (Safe_ops.sanitize_text_utf8 id)

let turn_prefix = "turn-attempt-terminal:"
let schedule_prefix keeper_name = "schedule-cancel:" ^ keeper_name ^ ":"

let turn ~admitted_revision ~source_ref =
  Printf.sprintf "%s%Ld:%s" turn_prefix admitted_revision source_ref

let schedule ~keeper_name ~admitted_revision ~source_ref =
  Printf.sprintf "%s%s:%Ld" (schedule_prefix keeper_name) source_ref admitted_revision

let transition_prefix = function
  | Law.Cancel -> "pending-cancel:"
  | Transfer -> "pending-transfer:"
  | Acknowledge | Complete -> "pending-source-terminal-ack:"

let transition action operator_operation_id =
  transition_prefix action ^ operator_operation_id

(* Both acknowledgement kinds share a wire prefix. A retirement carries
   only the operation id and the prefix, never evidence of completion. *)
let operation_of_transition id =
  List.find_map (fun action ->
    let prefix = transition_prefix action in
    if String.starts_with ~prefix id then
      let start = String.length prefix in
      let key = String.sub id start (String.length id - start) in
      if String.trim key = "" then None else Some key
    else None) [Law.Cancel; Transfer; Acknowledge]

let canonical reference revision =
  String_util.is_lowercase_sha256_hex reference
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

let is_operator ~keeper_name id =
  Law.available (issuer ~keeper_name id) false

let is_retired ~evicted_transition_ids id =
  Law.retired String.equal id (List.filter_map operation_of_transition evicted_transition_ids)

let available ~keeper_name ~operator_operation_id ~evicted_transition_ids =
  Law.available (issuer ~keeper_name operator_operation_id)
    (is_retired ~evicted_transition_ids operator_operation_id)
