module Actor = Keeper_owner_actor
module Command = Keeper_owner_command
module Store = Keeper_owner_store

(* [value] once the store moved the checkpoint, or a refusal when another
   writer had moved it first. *)
let when_updated value ~changed = function
  | Ok Keeper_chat_input_checkpoint.Input_checkpoint_updated -> Ok value
  | Ok (Keeper_chat_input_checkpoint.Input_checkpoint_source_changed _) -> Actor.refuse changed
  | Error error -> Error error
;;

let current_input (a : Actor.t) =
  match Actor.meta a with
  | None -> Actor.refuse "current input observation requires Keeper metadata"
  | Some meta ->
    let trace_id = meta.runtime.trace_id in
    Store.read a ~label:"observe current Keeper input" (fun store ->
      Keeper_chat_input_checkpoint.input_checkpoint store ~trace_id)
    |> Result.map (fun observation ->
      { Command.trace_id; session_root = a.session_root; observation })
;;

let begin_history_clear (a : Actor.t) caller =
  Actor.unless_leaving a (fun () ->
    match Actor.running_child a ~token:caller with
    | Some (meta, Keeper_turn_slot.Maintenance) ->
      let trace_id = meta.runtime.trace_id in
      Store.write a ~label:"admit operator history clear" (fun store ->
        Keeper_chat_input_checkpoint.history_clear_input_checkpoint store ~trace_id)
      |> Result.map (fun observed ->
        { Command.clear_child = caller
        ; clear_authority =
            Keeper_history_clear.authorize ~session_root:a.session_root ~trace_id ~observed })
    | Some (_, (Keeper_turn_slot.Autonomous | Keeper_turn_slot.Chat_operation)) | None ->
      Actor.refuse "history clear admission requires the original maintenance child")
;;

let commit_history_clear a (writer : Command.history_clear_writer) receipt =
  let authority = writer.clear_authority in
  match Actor.running_child a ~token:writer.clear_child with
  | Some (meta, Keeper_turn_slot.Maintenance)
    when Keeper_id.Trace_id.equal meta.runtime.trace_id (Keeper_history_clear.trace_id authority)
      && Keeper_history_clear.belongs_to receipt authority ->
    Store.write a ~label:"commit operator history input clear" (fun store ->
      Keeper_chat_input_checkpoint.commit_history_clear_input_checkpoint
        ~allow_turn_reset:(Keeper_history_clear.allows_turn_reset receipt)
        store
        ~trace_id:meta.runtime.trace_id ~observed:(Keeper_history_clear.predecessor authority)
        ~checkpoint:(Keeper_history_clear.checkpoint receipt))
    |> when_updated ()
         ~changed:"history clear input predecessor changed; reconcile both stores before a fresh clear"
  | Some (_, (Keeper_turn_slot.Autonomous | Keeper_turn_slot.Chat_operation | Keeper_turn_slot.Maintenance)) | None ->
    Actor.refuse "history clear receipt no longer belongs to its original maintenance child and trace"
;;

let begin_input (a : Actor.t) trace_id caller =
  Actor.unless_leaving a (fun () ->
    match Actor.running_child a ~token:caller with
    | Some (meta, ((Keeper_turn_slot.Autonomous | Keeper_turn_slot.Chat_operation) as input_lane))
      when Keeper_id.Trace_id.equal meta.runtime.trace_id trace_id ->
      let open Result.Syntax in
      let writer input_reference =
        Ok { Command.input_trace = trace_id; input_child = caller; input_lane; input_reference } in
      let* observed = Store.read a ~label:"capture input checkpoint predecessor" (fun store ->
        Keeper_chat_input_checkpoint.input_checkpoint store ~trace_id) in
      (match observed with
       | Keeper_chat_operation_store.Prior_input_unavailable ->
         Actor.refuse "prior input history is unavailable; reconcile before dispatch"
       | Input_unobserved -> writer None
       | Input_observed reference -> writer (Some reference))
    | Some (_, (Keeper_turn_slot.Autonomous | Keeper_turn_slot.Chat_operation | Keeper_turn_slot.Maintenance)) | None ->
      Actor.refuse "input writer requires the current executing child and trace")
;;

(* The child that captured [writer], while the checkpoint and the Keeper's
   trace are still the ones it captured. *)
let writes_input a (writer : Command.input_checkpoint_writer) ~lane (checkpoint : Keeper_checkpoint_ref.t) =
  match Actor.running_child a ~token:writer.input_child with
  | None -> false
  | Some (meta, running_lane) ->
    running_lane = writer.input_lane && running_lane = lane
    && Keeper_id.Trace_id.equal meta.runtime.trace_id writer.input_trace
    && Keeper_id.Trace_id.equal checkpoint.trace_id writer.input_trace
;;

let advance_input (a : Actor.t) (writer : Command.input_checkpoint_writer) change =
  let checkpoint, lane = match change with
    | Command.Autonomous_input {checkpoint; _} -> checkpoint, Keeper_turn_slot.Autonomous
    | Command.Direct_input {checkpoint; _} -> checkpoint, Keeper_turn_slot.Chat_operation in
  if not (writes_input a writer ~lane checkpoint)
  then Actor.refuse "input checkpoint writer no longer owns this executing child and trace"
  else
    Store.write a ~label:"publish exact input checkpoint" (fun store ->
      match change with
      | Command.Autonomous_input {checkpoint; allow_turn_reset} ->
        Keeper_chat_input_checkpoint.update_input_checkpoint ~allow_turn_reset store
          ~observed:writer.input_reference ~checkpoint
      | Command.Direct_input {operation_id; execution_digest; call_id; observed; checkpoint; allow_turn_reset} ->
        Keeper_chat_native_call.update_direct_input_checkpoint ~allow_turn_reset store ~now:(a.now ())
          ~operation_id ~execution_digest ~call_id ~observed
          ~observed_input:writer.input_reference ~checkpoint)
    |> when_updated { writer with input_reference = Some checkpoint }
         ~changed:"input checkpoint predecessor changed; reconcile actual owner"
;;

let bind_retired_input_cut (a : Actor.t) (writer : Command.input_checkpoint_writer)
    { Command.operation_id; execution_digest; observed; call; cut } =
  let checkpoint = Keeper_input_history_cut.checkpoint cut in
  Actor.unless_leaving a (fun () ->
    if not (writes_input a writer ~lane:Keeper_turn_slot.Chat_operation checkpoint)
    then Actor.refuse "input history cut requires its original direct child and trace"
    else
      match Keeper_input_history_cut.validate_native cut ~observed ~call with
      | Error detail -> Actor.refuse detail
      | Ok () ->
        Store.write a ~label:"bind retired input history cut" (fun store ->
          Keeper_chat_native_call.bind_direct_input_checkpoint store ~now:(a.now ())
            ~operation_id ~execution_digest ~observed ~call
            ~observed_input:writer.input_reference ~checkpoint)
        |> when_updated { writer with input_reference = Some checkpoint }
             ~changed:"input history cut predecessor changed; reconcile both owners")
;;

let native_call_writer (a : Actor.t) call_id =
  if Actor.Call_id_set.mem call_id a.writer_exited_calls
  then Command.Writer_exited
  else Command.Writer_unproven
;;

let update_native_call (a : Actor.t) ~operation_id ~execution_digest change =
  let persist () = Store.write a ~label:"persist direct native execution" (fun store ->
    Keeper_chat_native_call.update_direct_native_call store ~now:(a.now ())
      ~operation_id ~execution_digest change) in
  (* Bind admits a call for dispatch, a fresh one or a resumed one, so a
     stopping owner refuses it. Checkpoint and Terminal record what the
     bound call already did; its cancelled child still reports them
     while the owner drains, and the settlement reads them. *)
  match change with
  | Keeper_native_call.Bind {call; _} ->
    let response = Actor.unless_stopping a persist in
    (* From this bind on, this process writes the call's execution. *)
    if Result.is_ok response then (
      let call_id = call.Keeper_native_call.call_id in
      a.writer_exited_calls <- Actor.Call_id_set.remove call_id a.writer_exited_calls;
      a.inherited_calls <- Actor.Call_id_set.remove call_id a.inherited_calls);
    response
  | Keeper_native_call.Checkpoint _ | Keeper_native_call.Terminal _
  (* A stop can come right after it: the next process goes on from it. *)
  | Keeper_native_call.Go_on _ -> persist ()
  | Keeper_native_call.Reopen _ ->
    Actor.refuse "only a restart settlement opens an ended native call again"
  | Keeper_native_call.Release ->
    Actor.refuse "only the entry of an official client lets go of a native call"
;;

let record_answer_send (a : Actor.t) ~operation_id change =
  let persist () = Store.write a ~label:"record the answer's send" (fun store ->
    Keeper_chat_answer_send.record store ~now:(a.now ()) ~operation_id change) in
  match change with
  | Keeper_answer_send.Begin _ -> Actor.unless_stopping a persist
  | Keeper_answer_send.Confirm -> persist ()
;;
