let ( let* ) = Result.bind

type outcome =
  { interrupted : bool
  ; cancelled : int
  }

(* One queue read's page; the queue is read to its end page by page. *)
let queued_page_size = 100

(* A source that does not decode is not a Slack turn this thread started: the
   Slack gateway writes every source it submits through the same codec. A
   Slack source without its message's ts cannot be placed before the press,
   so it is not stopped. *)
let answers_session ~team_id ~user_id ~channel_id ~thread_ts ~pressed_at source =
  match Keeper_chat_operation_payload.source_of_json source with
  | Error _ -> false
  | Ok { Keeper_chat_operation_payload.continuation_channel; external_message_id; _ } ->
    match continuation_channel with
    | Keeper_continuation_channel.Slack
        { channel_id = channel; thread_ts = Some thread; user_id = actor; sender_team_id
        ; direct_messages_team_id; team_id = envelope; _ } ->
      let same_actor =
        String.equal actor user_id
        && Slack_sender_access.same_workspace ~workspace:team_id ~sender_team_id
             ~direct_messages_team_id ~team_id:envelope
      in
      let same_thread = String.equal channel_id channel && String.equal thread_ts thread in
      let not_later =
        match Option.bind external_message_id (fun id -> Result.to_option (Slack_ts.of_string id)) with
        | Some posted_at -> Slack_ts.compare posted_at pressed_at <= 0
        | None -> false
      in
      Connector_laws.stop_target same_actor same_thread not_later
    | Keeper_continuation_channel.Slack { thread_ts = None; _ }
    | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
      false
;;

let command_error result =
  Result.map_error Keeper_owner_registry.command_error_to_string result
;;

let interrupt_running ~base_path ~keeper_name ~answers ~authorize =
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
       let* allowed = authorize () in
       if not allowed then Ok false
       else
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

let stop ~base_path ~keeper_name ~team_id ~user_id ~authorize ~channel_id ~thread_ts ~pressed_at =
  let* pressed_at =
    match Slack_ts.of_string pressed_at with
    | Ok pressed_at -> Ok pressed_at
    | Error _ -> Error (Printf.sprintf "stop event_ts %S is not a Slack timestamp" pressed_at)
  in
  let answers = answers_session ~team_id ~user_id ~channel_id ~thread_ts ~pressed_at in
  (* Queued work goes first: interrupting first frees the slot, and the Owner
     would claim the next queued turn of this thread before its cancel. *)
  let* queued =
    queued_answering ~base_path ~keeper_name ~answers ~after_sequence:None []
  in
  let rec cancel cancelled = function
    | [] ->
      let* interrupted = interrupt_running ~base_path ~keeper_name ~answers ~authorize in
      Ok { interrupted; cancelled }
    | operation_id :: rest ->
      let* allowed = authorize () in
      if not allowed then Ok { interrupted = false; cancelled }
      else
        let* changed = cancel_queued ~base_path ~keeper_name operation_id in
        cancel (if changed then cancelled + 1 else cancelled) rest
  in
  cancel 0 queued
;;
