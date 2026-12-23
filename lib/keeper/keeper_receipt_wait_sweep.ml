open Result.Syntax
module Outbox = Keeper_client_tool_outbox
module Background = Keeper_execute_background
module Resolution = Keeper_receipt_wait_resolution
module Source = Keeper_receipt_wait_source

(* A run without a record is [Run_told None]: nothing will write its receipt
   any more. A wait for a schedule is recorded under the schedule's receipt key,
   which holds a character a request id cannot. The request store refuses such
   an id, and that refusal is what sends the wait to the schedule rows: the row
   that holds the key says whether the wake can still write the receipt. *)
type record =
  | Receipt_to_come
  | Run_told of Keeper_msg_async.ended Keeper_msg_async.record option
  | Schedule_ended

(* The sweep reads the schedule's receipt state, not its row, so it has no
   channel for a lost schedule's receipt. That receipt is owned by the wait it
   settles and wakes nothing. *)
let lost_schedule_origin =
  Keeper_continuation_channel.unrouted
    "a lost schedule receipt is written by the wait sweep, which does not read \
     the schedule's result destination"
;;

(* A key with no row is a schedule that was pruned, or that an edit made deliver
   to the queue: it will not write this receipt. *)
let record_of_receipt_state = function
  | Some Source.Waiting -> Receipt_to_come
  | Some Source.Ended | None -> Schedule_ended
;;

let read_schedule_record ~base_path ~keeper_name request_id =
  let* receipt_key =
    Schedule_supported_kinds.receipt_key_of_string request_id
    |> Result.map_error (fun detail ->
      Printf.sprintf "wait %s is not a request id or a receipt key: %s" request_id detail)
  in
  let* state = Source.find_receipt_state ~base_path ~keeper_name receipt_key in
  Ok (record_of_receipt_state state)
;;

let read_record ~base_path ~keeper_name request_id =
  match Keeper_msg_async.load_canonical_request ~base_path ~caller:keeper_name request_id with
  | Keeper_msg_async.Found (Keeper_msg_async.Open _) -> Ok Receipt_to_come
  | Keeper_msg_async.Found (Keeper_msg_async.Closed run) -> Ok (Run_told (Some run))
  | Keeper_msg_async.Absent -> Ok (Run_told None)
  | Keeper_msg_async.Rejected Keeper_msg_async.Invalid_request_id ->
    read_schedule_record ~base_path ~keeper_name request_id
  | Keeper_msg_async.Unreadable reason ->
    Error (Printf.sprintf "request %s is unreadable: %s" request_id reason)
  | Keeper_msg_async.Rejected
      (( Keeper_msg_async.Invalid_base_path _
       | Keeper_msg_async.Invalid_caller
       | Keeper_msg_async.Caller_mismatch ) as rejection) ->
    Error
      (Printf.sprintf
         "request %s is not readable by this Keeper: %s"
         request_id
         (Yojson.Safe.to_string (Keeper_msg_async.access_rejection_to_json rejection)))
;;

(* The request record is read before the outbox. A run is closed only after its
   receipt was written, or when nobody was left to tell. So a run of this Keeper
   that is closed and has no receipt in an outbox read taken afterwards had it,
   and another turn took it. The other order lets a run be closed between the
   two reads. [Ok None] is a wait with nothing to settle. *)
type lost =
  | Lost_run of Keeper_msg_async.ended Keeper_msg_async.record option
  | Lost_schedule

let lost_source ~base_path ~keeper_name request_id =
  let* record = read_record ~base_path ~keeper_name request_id in
  let lost =
    match record with
    | Receipt_to_come -> None
    | Run_told run -> Some (Lost_run run)
    | Schedule_ended -> Some Lost_schedule
  in
  match lost with
  | None -> Ok None
  | Some _ ->
    let* snapshot =
      Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt
    in
    if Outbox.contains_call snapshot ~call_id:request_id then Ok None else Ok lost
;;

(* The Owner writes the receipt and resolves the wait in one command, and only
   while the wait is still pending. This sweep read the request record and the
   outbox some time ago, and the receipt it saw missing may since have arrived,
   been read and acknowledged by the run that waited. That run's end left no
   receipt and no pending wait, and a second receipt written now would be read
   by an unrelated run. *)
let settle_one ~base_path ~keeper_name request_id lost =
  let retain () =
    match lost with
    | Lost_run run -> Background.retain_for_wait ~base_path ~keeper_name ~request_id ~run
    | Lost_schedule ->
      let* receipt_key =
        Schedule_supported_kinds.receipt_key_of_string request_id
      in
      Keeper_schedule_receipt.retain_unfinished
        ~base_path ~keeper_name ~origin:lost_schedule_origin ~receipt_key
  in
  match
    Keeper_owner_registry.settle_lost_receipt ~base_path ~keeper_name ~request_id ~retain
  with
  | Ok
      ( Keeper_chat_receipts.Receipt_resolved
      | Keeper_chat_receipts.Receipt_already_arrived
      | Keeper_chat_receipts.Receipt_without_owner ) -> Ok ()
  | Error error ->
    Error
      (Printf.sprintf
         "lost source of %s could not be settled: %s"
         request_id
         (Keeper_owner_registry.command_error_to_string error))
;;

let settle_lost ~base_path ~keeper_name =
  let* pending = Resolution.pending_requests ~base_path ~keeper_name in
  let failures =
    List.filter_map
      (fun request_id ->
         match
           let* lost = lost_source ~base_path ~keeper_name request_id in
           match lost with
           | None -> Ok ()
           | Some lost -> settle_one ~base_path ~keeper_name request_id lost
         with
         | Ok () -> None
         | Error detail -> Some detail)
      pending
  in
  match failures with
  | [] -> Ok ()
  | _ :: _ -> Error (String.concat "; " failures)
;;

let after_wait ~base_path ~keeper_name =
  let arrived = Resolution.arrived ~base_path ~keeper_name in
  let settled = settle_lost ~base_path ~keeper_name in
  match arrived, settled with
  | Ok (), Ok () -> Ok ()
  | Error detail, Ok () | Ok (), Error detail -> Error detail
  | Error first, Error second -> Error (first ^ "; " ^ second)
;;
