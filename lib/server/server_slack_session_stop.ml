let ( let* ) = Result.bind

type outcome =
  { interrupted : bool
  ; cancelled : int
  }

(* One queue read's page; the queue is read to its end page by page. *)
let queued_page_size = 100

(* A Slack timestamp is "<seconds>.<microseconds>" with six fraction digits,
   on Slack's clock. Parsed into a pair so two of them compare as numbers. *)
let slack_ts_digits = 6

let parse_slack_ts ts =
  match String.split_on_char '.' ts with
  | [ seconds; micros ] when String.length micros = slack_ts_digits ->
    (match int_of_string_opt seconds, int_of_string_opt micros with
     | Some seconds, Some micros -> Some (seconds, micros)
     | (Some _ | None), (Some _ | None) -> None)
  | [ _; _ ] | [] | [ _ ] | _ :: _ :: _ :: _ -> None
;;

(* A source that does not decode is not a Slack turn this thread started: the
   Slack gateway writes every source it submits through the same codec. A
   Slack source without its message's ts cannot be placed before the press,
   so it is not stopped. *)
let answers_session ~channel_id ~thread_ts ~pressed_at source =
  match Keeper_chat_operation_payload.source_of_json source with
  | Error _ -> false
  | Ok { Keeper_chat_operation_payload.continuation_channel; external_message_id; _ } ->
    let same_thread =
      match continuation_channel with
      | Keeper_continuation_channel.Slack
          { channel_id = source_channel; thread_ts = Some source_thread; _ } ->
        String.equal source_channel channel_id && String.equal source_thread thread_ts
      | Keeper_continuation_channel.Slack { thread_ts = None; _ }
      | Keeper_continuation_channel.Dashboard _
      | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Telegram _
      | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _
      | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ -> false
    in
    same_thread
    &&
    match Option.bind external_message_id parse_slack_ts with
    | Some posted_at -> compare posted_at pressed_at <= 0
    | None -> false
;;

let command_error result =
  Result.map_error Keeper_owner_registry.command_error_to_string result
;;

let interrupt_running ~base_path ~keeper_name ~answers =
  let* projection =
    Keeper_owner_registry.operation_projection ~base_path ~keeper_name
    |> Result.map_error Keeper_owner_registry.lookup_error_to_string
  in
  match projection.Keeper_owner.running_operation_id with
  | None -> Ok false
  | Some operation_id ->
    let* operation =
      Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id
      |> command_error
    in
    (match operation with
     | None -> Ok false
     | Some operation when not (answers operation.Keeper_chat_operation.source) ->
       Ok false
     | Some _ ->
       let* result, _control_token =
         Keeper_owner_registry.pause_running_operation ~base_path ~keeper_name
           operation_id
         |> command_error
       in
       (match result with
        | Keeper_owner.Interrupt_result Keeper_owner.Operation_interrupt_signalled
        | Keeper_owner.Pending_admission_paused -> Ok true
        | Keeper_owner.Interrupt_result
            ( Keeper_owner.Operation_not_current _
            | Keeper_owner.Operation_settling
            | Keeper_owner.Operation_maintenance_running
            | Keeper_owner.Operation_slot_held_by_autonomous_turn ) ->
          (* The operation finished or moved on between the read and the
             interrupt: nothing of this thread is running any more. *)
          Ok false
        | Keeper_owner.Interrupt_result (Keeper_owner.Operation_interrupt_failed detail) ->
          Error detail))
;;

let rec queued_answering ~base_path ~keeper_name ~answers ~after_sequence found =
  let* page =
    Keeper_owner_registry.list_queued_operations ~base_path ~keeper_name
      ~after_sequence ~limit:queued_page_size
    |> command_error
  in
  let found =
    List.fold_left
      (fun found (operation : Keeper_chat_operation.t) ->
         if answers operation.source then operation.operation_id :: found else found)
      found page
  in
  match List.rev page with
  | last :: _ when List.length page = queued_page_size ->
    queued_answering ~base_path ~keeper_name ~answers
      ~after_sequence:(Some last.Keeper_chat_operation.sequence) found
  | _ :: _ | [] -> Ok (List.rev found)
;;

(* The Owner claims queued work between this read and the cancel. A cancel
   the Owner refuses is judged by the operation's state, read again: one that
   left the queue moved on, and [stop] interrupts it next if it now runs. *)
let cancel_queued ~base_path ~keeper_name operation_id =
  match
    Keeper_owner_registry.cancel_queued_operation ~base_path ~keeper_name operation_id
  with
  | Ok _ -> Ok true
  | Error refusal ->
    let* operation =
      Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id
      |> command_error
    in
    (match operation with
     | Some { Keeper_chat_operation.state = Keeper_chat_operation.Queued; _ } ->
       Error (Keeper_owner_registry.command_error_to_string refusal)
     | Some
         { state =
             ( Keeper_chat_operation.Running _ | Keeper_chat_operation.Succeeded _
             | Keeper_chat_operation.Failed _ | Keeper_chat_operation.Cancelled _ )
         ; _ }
     | None -> Ok false)
;;

let stop ~base_path ~keeper_name ~channel_id ~thread_ts ~pressed_at =
  let* pressed_at =
    match parse_slack_ts pressed_at with
    | Some pressed_at -> Ok pressed_at
    | None -> Error (Printf.sprintf "stop event_ts %S is not a Slack timestamp" pressed_at)
  in
  let answers = answers_session ~channel_id ~thread_ts ~pressed_at in
  (* Queued work goes first: interrupting first frees the slot, and the Owner
     would claim the next queued turn of this thread before its cancel. *)
  let* queued =
    queued_answering ~base_path ~keeper_name ~answers ~after_sequence:None []
  in
  let* cancelled =
    List.fold_left
      (fun cancelled operation_id ->
         let* cancelled = cancelled in
         let* was_cancelled = cancel_queued ~base_path ~keeper_name operation_id in
         Ok (if was_cancelled then cancelled + 1 else cancelled))
      (Ok 0) queued
  in
  let* interrupted = interrupt_running ~base_path ~keeper_name ~answers in
  Ok { interrupted; cancelled }
;;
