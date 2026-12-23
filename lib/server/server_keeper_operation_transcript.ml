type settlement =
  | Runtime_deferred
  | Reply of string
  | Request_failed of
      { content : string
      ; failure_kind : Keeper_request_failure.Failure_kind.t option
      }

type run =
  | First_run
  | Reopened of Keeper_native_call.t
  | Resumed of Keeper_semantic_execution.gate_checkpoint
  | Restarted of Keeper_semantic_execution.input_restart

(* An operation whose native call is still open has no stored continuation, so
   the call alone tells its next run from a first one. *)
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
     | Keeper_native_call.Active call -> Reopened call
     | Keeper_native_call.No_native_call
     | Keeper_native_call.Terminal_unacknowledged _ -> First_run)

let tool_delivery_key ~operation_id ~run =
  let open Result.Syntax in
  (* JSON framing preserves arbitrary identifiers without ambiguous string
     concatenation. *)
  let named_run names =
    let canonical = Yojson.Safe.to_string (`List (List.map (fun s -> `String s) names)) in
    let* continuation_id = Keeper_chat_delivery_identity.Request_id.of_string
      (Agent_core_sha256.(digest_string canonical |> to_hex)) in
    Ok (Keeper_chat_delivery_identity.Operation_native {operation_id; continuation_id}) in
  match run with
    | First_run -> Ok (Keeper_chat_delivery_identity.Operation operation_id)
    | Reopened call -> named_run [ "native_call"; call.call_id ]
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

let committed_tool_events ~operation_id ~run tool_calls =
  Result.map
    (fun delivery_key ->
      List.map
        (fun ({ execution_id; ordinal } : Keeper_chat_store.tool_ownership) ->
          Keeper_chat_events.Tool_transcript_committed { delivery_key; execution_id; ordinal })
        (Keeper_chat_store.tool_ownerships tool_calls))
    (tool_delivery_key ~operation_id ~run)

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
    | Some _, (Runtime_deferred | Request_failed _), _ ->
      Error "reply capture requires a terminal assistant reply"
  in
  let delivery_key = Keeper_chat_delivery_identity.Operation operation_id in
  let* tool_delivery_key = tool_delivery_key ~operation_id ~run in
  let tools_only () = match tool_calls with
    | [] -> Ok ()
    | _ -> Keeper_chat_store.append_tool_calls_once ~base_dir ~keeper_name
        ~delivery_key:tool_delivery_key ~tool_calls ?surface ?conversation_id ?turn_ref ()
        |> Result.map (fun _ -> ()) in
  let terminal append =
    let* terminal_tools = match run with
      | First_run -> Ok tool_calls
      | Reopened _ | Resumed _ | Restarted _ -> let* () = tools_only () in Ok [] in
    append terminal_tools |> Result.map (fun _ -> ()) in
  match settlement with
  | Runtime_deferred -> tools_only ()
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
