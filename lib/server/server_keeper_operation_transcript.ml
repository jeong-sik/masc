type settlement =
  | Runtime_deferred
  | Words_before_waiting of
      { content : string
      ; turn_ref : Ids.Turn_ref.t
      }
  | Reply of string
  | Request_failed of
      { content : string
      ; failure_kind : Keeper_request_failure.Failure_kind.t option
      }

type earlier_run =
  | Stored_wait
  | Open_call
  | Cut_off

type run =
  | First_run
  | Later_run of
      { first_seq : int
      ; earlier : earlier_run
      }

(* The run that stored a restart is the last one with an end. The input starts
   over there, so a run that was cut before it is as untold as it was. One that
   was cut after it did not take the restart up and did nothing. *)
let rec cut_before_an_end = function
  | [] -> false
  | run :: later ->
    (not (Keeper_chat_runs.has_end run) && List.exists Keeper_chat_runs.has_end later)
    || cut_before_an_end later

let run_of_claim ~first_seq ~runs ~(pending : Keeper_direct_gate_continuation.pending option)
    ~native_call =
  let open Result.Syntax in
  let later earlier = Later_run { first_seq; earlier } in
  match pending, native_call with
  | Some (Keeper_direct_gate_continuation.Input_restart _), _ ->
    let+ runs = runs () in
    later (if cut_before_an_end runs then Cut_off else Stored_wait)
  | Some
      ( Keeper_direct_gate_continuation.Bound_checkpoint _
      | Keeper_direct_gate_continuation.Bound_official_client _
      | Keeper_direct_gate_continuation.Checkpoint_reconciliation
      | Keeper_direct_gate_continuation.Input_wait _ ), _ ->
    Ok (later Stored_wait)
  | None, Keeper_native_call.Active _ -> Ok (later Open_call)
  | None, (Keeper_native_call.No_native_call | Keeper_native_call.Terminal_unacknowledged _) ->
    Ok (if first_seq = 0 then First_run else later Cut_off)

let takes_its_input_again = function
  | Later_run { earlier = Cut_off; _ } -> true
  | Later_run { earlier = Stored_wait | Open_call; _ } | First_run -> false

(* A request can stop for an approval more than once, each time in a turn of
   its own. *)
let words_before_waiting_key ~operation_id ~turn_ref =
  Keeper_chat_runs.named_key ~operation_id
    [ Keeper_turn_outcome.to_label Keeper_turn_outcome.Awaiting_gate_approval
    ; Ids.Turn_ref.to_string turn_ref ]

let tool_delivery_key ~operation_id ~run =
  match run with
  | First_run -> Ok (Keeper_chat_delivery_identity.Operation operation_id)
  | Later_run { first_seq; earlier = _ } ->
    Keeper_chat_runs.later_run_key ~operation_id ~first_seq

(* A run that goes on with an open call restores the calls of the turn that was
   cut without the executions of their results. The journal has them from the
   run that got the results. *)
let name_restored_executions ~base_dir ~keeper_name ~operation_id tool_calls =
  let operation_id = Keeper_chat_delivery_identity.Request_id.to_string operation_id in
  let names_one_call call_id =
    String.trim call_id <> ""
    && List.length
         (List.filter
            (fun (call : Keeper_chat_store.tool_call) -> String.equal call.call_id call_id)
            tool_calls)
       = 1 in
  match Keeper_chat_failure_projection.journal_trail ~base_path:base_dir ~keeper_name ~operation_id with
  | Ok trail ->
    List.map
      (fun (call : Keeper_chat_store.tool_call) ->
        match call.execution_id with
        | None when names_one_call call.call_id ->
          { call with
            execution_id =
              Keeper_chat_tool_trail.execution_of_provider_call trail ~call_id:call.call_id }
        | None | Some _ -> call)
      tool_calls
  | Error detail ->
    Log.Keeper.error ~keeper_name
      "operation %s goes on with an open call: its journal cannot be read, so its restored tool calls keep no execution: %s"
      operation_id detail;
    tool_calls

(* The calls whose rows this run writes. A call of the cut turn can have its row
   already, from the run that was cut. *)
let row_calls ~base_dir ~keeper_name ~operation_id ~run tool_calls =
  match run with
  | First_run | Later_run { earlier = Stored_wait | Cut_off; _ } -> Ok tool_calls
  | Later_run { earlier = Open_call; _ } ->
    let open Result.Syntax in
    let* delivery_key = tool_delivery_key ~operation_id ~run in
    name_restored_executions ~base_dir ~keeper_name ~operation_id tool_calls
    |> Keeper_chat_store.tool_calls_without_row_elsewhere ~base_dir ~keeper_name ~delivery_key

(* A row for every call in the journal that ran and has none. *)
let write_missing_rows ~base_dir ~keeper_name ~operation_id ~delivery_key ?surface
    ?conversation_id () =
  let open Result.Syntax in
  let* trail =
    Keeper_chat_failure_projection.journal_trail ~base_path:base_dir ~keeper_name
      ~operation_id:(Keeper_chat_delivery_identity.Request_id.to_string operation_id)
  in
  let* tool_calls =
    Keeper_chat_tool_trail.executed_calls trail
    |> Keeper_chat_store.tool_calls_without_row_elsewhere ~base_dir ~keeper_name ~delivery_key
  in
  match tool_calls with
  | [] -> Ok ()
  | _ :: _ ->
    Keeper_chat_store.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key ~tool_calls
      ?surface ?conversation_id ()
    |> Result.map (fun (_ : Keeper_chat_store.append_once_result) -> ())

let keep_calls_of_cut_runs ~base_dir ~keeper_name ~operation_id ~run ?surface ?conversation_id () =
  match run with
  | First_run | Later_run { earlier = Stored_wait; _ } -> Ok ()
  | Later_run { first_seq; earlier = Open_call | Cut_off } ->
    Result.bind (Keeper_chat_runs.before_run_key ~operation_id ~first_seq) (fun delivery_key ->
      write_missing_rows ~base_dir ~keeper_name ~operation_id ~delivery_key ?surface
        ?conversation_id ())

let keep_calls_of_cancelled_request ~base_dir ~keeper_name ~operation_id ?surface
    ?conversation_id () =
  Result.bind (Keeper_chat_runs.cancelled_in_queue_key ~operation_id) (fun delivery_key ->
    write_missing_rows ~base_dir ~keeper_name ~operation_id ~delivery_key ?surface
      ?conversation_id ())

let committed_tool_events ~base_dir ~keeper_name ~operation_id ~run tool_calls =
  let open Result.Syntax in
  let* delivery_key = tool_delivery_key ~operation_id ~run in
  let+ tool_calls = row_calls ~base_dir ~keeper_name ~operation_id ~run tool_calls in
  List.map
    (fun ({ execution_id; ordinal } : Keeper_chat_store.tool_ownership) ->
      Keeper_chat_events.Tool_transcript_committed { delivery_key; execution_id; ordinal })
    (Keeper_chat_store.tool_ownerships tool_calls)

let persist ~base_dir ~keeper_name ~operation_id ~run ~settlement
    ~tool_calls ?surface ?conversation_id ?blocks ?turn_ref ?reply_capture ?stream_lifecycle () =
  let open Result.Syntax in
  let* () =
    match reply_capture, settlement, turn_ref with
    | None, _, _ -> Ok ()
    | Some (receipt : Keeper_reply_capture.t), Reply _, Some row_turn
      when Ids.Turn_ref.equal receipt.turn_ref row_turn -> Ok ()
    | Some _, Reply _, (Some _ | None) ->
      Error "reply capture does not match the assistant row's turn"
    | Some _, (Runtime_deferred | Words_before_waiting _ | Request_failed _), _ ->
      Error "reply capture requires a terminal assistant reply"
  in
  let delivery_key = Keeper_chat_delivery_identity.Operation operation_id in
  let* tool_delivery_key = tool_delivery_key ~operation_id ~run in
  let* tool_calls = row_calls ~base_dir ~keeper_name ~operation_id ~run tool_calls in
  let tools_only () = match tool_calls with
    | [] -> Ok ()
    | _ -> Keeper_chat_store.append_tool_calls_once ~base_dir ~keeper_name
        ~delivery_key:tool_delivery_key ~tool_calls ?surface ?conversation_id ?turn_ref ()
        |> Result.map (fun _ -> ()) in
  let terminal append =
    let* terminal_tools = match run with
      | First_run -> Ok tool_calls
      | Later_run _ -> let* () = tools_only () in Ok [] in
    append terminal_tools |> Result.map (fun _ -> ()) in
  match settlement with
  | Runtime_deferred -> tools_only ()
  | Words_before_waiting { content; turn_ref } ->
    let* () = tools_only () in
    let* delivery_key = words_before_waiting_key ~operation_id ~turn_ref in
    Keeper_chat_store.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
      ~content ?surface ?conversation_id ?blocks ~turn_ref ?stream_lifecycle ()
    |> Result.map (fun _ -> ())
  | Reply content ->
    terminal (fun tool_calls ->
      Keeper_chat_store.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
        ~content ?surface ?conversation_id ~tool_calls ?blocks ?turn_ref ?reply_capture ?stream_lifecycle ())
  | Request_failed { content; failure_kind } ->
    terminal (fun tool_calls ->
      Keeper_chat_store.append_request_failure_once ~base_dir ~keeper_name ~delivery_key
        ~content ?failure_kind
        ~route:(Lazy.from_val { Keeper_chat_store.Row_route.surface; conversation_id })
        ~tool_calls ?blocks ?turn_ref ?stream_lifecycle ())
