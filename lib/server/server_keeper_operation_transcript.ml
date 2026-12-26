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

type run =
  | First_run
  | Reopened of { name : string }
  | Resumed of Keeper_semantic_execution.gate_checkpoint
  | Restarted of Keeper_semantic_execution.input_restart

(* An operation whose native call is still open has no stored continuation, so
   the call alone tells its next run from a first one. Restarts can cut runs of
   one call, and each run numbers its rows from zero, so the call does not name
   the run. *)
let run_of_claim ~pending ~native_call =
  match pending with
  | Some (Keeper_direct_gate_continuation.Bound_checkpoint checkpoint) ->
    Resumed (Keeper_semantic_execution.Agent_core checkpoint)
  | Some (Keeper_direct_gate_continuation.Bound_official_client checkpoint) ->
    Resumed (Keeper_semantic_execution.Official_client checkpoint)
  | Some (Keeper_direct_gate_continuation.Input_restart restart) -> Restarted restart
  | Some
      ( Keeper_direct_gate_continuation.Input_wait _
      | Keeper_direct_gate_continuation.Checkpoint_reconciliation )
  | None ->
    (match native_call with
     | Keeper_native_call.Active _ | Keeper_native_call.Goes_on _ -> Reopened { name = Random_id.uuid_v7 () }
     | Keeper_native_call.No_native_call
     | Keeper_native_call.Terminal_unacknowledged _ -> First_run)

(* JSON framing preserves arbitrary identifiers without ambiguous string
   concatenation. *)
let named_run ~operation_id names =
  let canonical = Yojson.Safe.to_string (`List (List.map (fun s -> `String s) names)) in
  Agent_core_sha256.hex canonical
  |> Keeper_chat_delivery_identity.Request_id.of_string
  |> Result.map (fun continuation_id ->
    Keeper_chat_delivery_identity.Operation_native {operation_id; continuation_id})

(* A request can stop for an approval more than once, each time in a turn of
   its own. *)
let words_before_waiting_key ~operation_id ~turn_ref =
  named_run ~operation_id
    [ Keeper_turn_outcome.to_label Keeper_turn_outcome.Awaiting_gate_approval
    ; Ids.Turn_ref.to_string turn_ref ]

let tool_delivery_key ~operation_id ~run =
  let named_run = named_run ~operation_id in
  match run with
    | First_run -> Ok (Keeper_chat_delivery_identity.Operation operation_id)
    | Reopened { name } -> named_run [ "reopened"; name ]
    | Resumed (Keeper_semantic_execution.Agent_core checkpoint) ->
      Ok (Keeper_chat_delivery_identity.Operation_checkpoint {operation_id; checkpoint})
    | Resumed (Keeper_semantic_execution.Official_client checkpoint) ->
      (* The captured native turn distinguishes attempts. *)
      named_run
        [ Keeper_semantic_execution.official_client_kind_to_string checkpoint.client_kind
        ; checkpoint.runtime_id; checkpoint.session_id; checkpoint.turn_id ]
    | Restarted restart ->
      named_run
        [ Keeper_turn_outcome.to_label Keeper_turn_outcome.Input_restart
        ; string_of_int restart.attempt ]

(* A reopened run restores the calls of the turn that was cut without the
   executions of their results. The journal has them from the run that got the
   results. *)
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
      "reopened operation %s: its journal cannot be read, so its restored tool calls keep no execution: %s"
      operation_id detail;
    tool_calls

(* The calls whose rows this run writes. A call of the cut turn can have its row
   already, from the run that was cut. *)
let row_calls ~base_dir ~keeper_name ~operation_id ~run tool_calls =
  match run with
  | First_run | Resumed _ | Restarted _ -> Ok tool_calls
  | Reopened { name = _ } ->
    let open Result.Syntax in
    let* delivery_key = tool_delivery_key ~operation_id ~run in
    name_restored_executions ~base_dir ~keeper_name ~operation_id tool_calls
    |> Keeper_chat_store.tool_calls_without_row_elsewhere ~base_dir ~keeper_name ~delivery_key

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
      | Reopened { name = _ } | Resumed _ | Restarted _ -> let* () = tools_only () in Ok [] in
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
