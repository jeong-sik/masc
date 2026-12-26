module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id
module Actor = Keeper_owner_actor
module Command = Keeper_owner_command
module Store = Keeper_owner_store

(* The queued operation that waits for input, and the wait it must be answered
   by, read from its own retained checkpoint. *)
let original_wait (a : Actor.t) store ~trace_id ~operation_id ~request =
  let open Result.Syntax in
  let invalid detail = Error (Keeper_chat_operation_store.Invalid_input detail) in
  let* operation = Keeper_chat_operation_store.get store operation_id in
  let* operation = match operation with
    | Some operation -> Ok operation
    | None -> Error (Keeper_chat_operation_store.Unknown_operation operation_id) in
  let* native = Keeper_chat_native_call.direct_native_call store ~operation_id in
  let* call = match native with
    | Keeper_native_call.Terminal_unacknowledged (call,{Agent_core.Agent.recovery=Retire;_}) -> Ok call
    | Keeper_native_call.No_native_call | Active _ | Goes_on _
    | Terminal_unacknowledged (_, {Agent_core.Agent.recovery=Operator_repair_required Effect_outcome_unknown;_}) ->
      Error Keeper_chat_operation_store.Native_call_unsettled in
  let* observation = Keeper_chat_input_checkpoint.input_checkpoint store ~trace_id in
  let* reference = match observation with
    | Keeper_chat_operation_store.Input_observed reference
        when Keeper_id.Trace_id.equal reference.trace_id trace_id
          && Keeper_checkpoint_ref.equal call.checkpoint reference -> Ok reference
    | Input_observed _ | Input_unobserved | Prior_input_unavailable ->
      invalid "direct input wait no longer names the original owned native checkpoint" in
  let session_dir = Filename.concat a.session_root (Keeper_id.Trace_id.to_string trace_id) in
  let* snapshot = Keeper_checkpoint_store.load_retained_exact_snapshot ~session_dir ~reference
    |> Result.map_error (fun error -> Keeper_chat_operation_store.Invalid_input (match error with
      | Keeper_checkpoint_store.Source_unavailable error -> Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error
      | Source_changed _ -> "owned input retained bytes changed"
      | Candidate_identity_invalid error -> Keeper_checkpoint_store.checkpoint_identity_error_to_string error
      | Candidate_session_mismatch _ -> "owned input retained trace changed"
      | Candidate_turn_regressed _ -> "owned input retained turn changed"
      | Candidate_unencodable error -> Agent_core.Error.to_string error
      | Candidate_content_mismatch _ -> "owned input retained content changed"
      | Candidate_not_after_base _ -> "owned input retained tail is not after its base"
      | Objects_not_installed error -> Keeper_checkpoint_object_store.write_error_to_string error
      | Commit_not_installed _ -> "owned input retained installation is unconfirmed")) in
  let checkpoint = Keeper_checkpoint_store.exact_snapshot_checkpoint snapshot in
  let* frame = Keeper_repetition_context.load checkpoint.context
    |> Result.map_error (fun error -> Keeper_chat_operation_store.Invalid_input (Keeper_repetition_snapshot.error_to_string error)) in
  let* () = match Keeper_repetition_snapshot.active frame with
    | Some scope when Keeper_execution_scope_id.equal scope
        (Keeper_execution_scope_id.direct_operation operation_id) -> Ok ()
    | Some _ | None -> invalid "owned input checkpoint does not retain its original operation scope" in
  let* pending = match checkpoint.pending_input with
    | Some pending -> Ok pending
    | None -> invalid "owned input checkpoint has no pending request" in
  let* () =
    if Keeper_semantic_execution.equal_pending_input pending {pending with request}
    then Ok ()
    else invalid "visible input request differs from its original retained waiting request" in
  (* pending.run_id is the lifecycle invocation, not the native locator run ID.
     Their binding is the original child's published, retired exact checkpoint. *)
  let* waiting = Keeper_semantic_execution.input_wait
      ~checkpoint:(Keeper_checkpoint_store.exact_snapshot_reference snapshot) ~pending
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail) in
  Ok (operation,waiting)
;;

let defer (a : Actor.t) ~operation_id ~child ~request =
  match Actor.running_child a ~token:child with
  | Some (meta, Keeper_turn_slot.Chat_operation)
    when Option.equal Operation_id.equal (Actor.running_operation_id a) (Some operation_id) ->
    let open Result.Syntax in
    let* operation, waiting = Store.read a ~label:"read exact original input wait" (fun store ->
      original_wait a store ~trace_id:meta.runtime.trace_id ~operation_id ~request) in
    Store.write a ~label:"defer original direct input wait" (fun store ->
      Keeper_chat_input_wait.defer_direct_input_wait store ~now:(a.now ())
        ~operation_id ~execution_digest:operation.Chat_operation.execution_digest ~waiting)
  | Some (_, (Keeper_turn_slot.Autonomous | Keeper_turn_slot.Chat_operation | Keeper_turn_slot.Maintenance)) | None ->
    Actor.refuse "input waiting requires its original executing direct child"
;;

(* The metadata of an unpaused Keeper whose running maintenance child is
   [token] and whose trace is still the one that waits. *)
let answering_child a ~token (waiting : Keeper_semantic_execution.input_wait) =
  match Actor.running_child a ~token with
  | Some (meta, Keeper_turn_slot.Maintenance)
    when not meta.paused
      && Keeper_id.Trace_id.equal meta.runtime.trace_id waiting.checkpoint.trace_id -> Some meta
  | Some (_, (Keeper_turn_slot.Autonomous | Keeper_turn_slot.Chat_operation | Keeper_turn_slot.Maintenance)) | None -> None
;;

let begin_response (a : Actor.t) ~operation_id ~observed ~child =
  Actor.unless_leaving a (fun () ->
    match answering_child a ~token:child observed with
    | None -> Actor.refuse "response admission requires its unpaused original maintenance child and trace"
    | Some meta ->
      Store.read a ~label:"capture original direct input response" (fun store ->
        let open Result.Syntax in
        let* operation = Keeper_chat_operation_store.get store operation_id in
        let* operation = match operation with
          | Some ({Chat_operation.state=Queued;_} as operation) -> Ok operation
          | Some {state=(Running _ | Succeeded _ | Failed _ | Cancelled _);_} | None ->
            Error (Keeper_chat_operation_store.Invalid_input "response original operation is no longer queued") in
        let* waiting = Keeper_chat_input_wait.direct_input_wait store ~operation_id in
        let* input = Keeper_chat_input_checkpoint.input_checkpoint store ~trace_id:meta.runtime.trace_id in
        let* recorded = Keeper_chat_input_wait.direct_input_response_intent store ~operation_id in
        match waiting, input with
        | Some waiting, Keeper_chat_operation_store.Input_observed reference
            when Keeper_semantic_execution.equal_input_wait waiting observed
              && Keeper_checkpoint_ref.equal reference waiting.checkpoint ->
          Ok { Command.response_child = child
             ; response_operation = operation_id
             ; response_digest = operation.Chat_operation.execution_digest
             ; response_authority =
                 Keeper_input_wait_response.authorize ~session_root:a.session_root ~operation_id
                   ~waiting ~destination:Keeper_semantic_execution.Canonical_input ~recorded
             }
        | (Some _ | None), (Input_observed _ | Input_unobserved | Prior_input_unavailable) ->
          Error (Keeper_chat_operation_store.Invalid_input "response no longer names the exact original wait and input owner")))
;;

(* Whether the child that captured [writer] still answers the same wait. *)
let still_answers a (writer : Command.input_response_writer) =
  Option.is_some
    (answering_child a ~token:writer.response_child
       (Keeper_input_wait_response.waiting writer.response_authority))
;;

let prepare_response (a : Actor.t) (writer : Command.input_response_writer) plan =
  Actor.unless_leaving a (fun () ->
    if still_answers a writer
       && Keeper_input_wait_response.plan_belongs_to plan writer.response_authority
    then
      Store.write a ~label:"record original input response intent" (fun store ->
        Keeper_chat_input_wait.prepare_direct_input_response store ~now:(a.now ())
          ~operation_id:writer.response_operation ~execution_digest:writer.response_digest
          ~intent:(Keeper_input_wait_response.planned_intent plan))
    else Actor.refuse "response intent lost its original unpaused maintenance child and trace")
;;

let commit_response (a : Actor.t) (writer : Command.input_response_writer) receipt =
  if still_answers a writer
     && Keeper_input_wait_response.belongs_to receipt writer.response_authority
  then
    Store.write a ~label:"accept original direct input response" (fun store ->
      Keeper_chat_input_wait.resolve_direct_input_wait store ~now:(a.now ())
        ~operation_id:writer.response_operation ~execution_digest:writer.response_digest
        ~installed:(Keeper_input_wait_response.installed_intent receipt))
  else Actor.refuse "response receipt lost its original unpaused maintenance child and trace"
;;
