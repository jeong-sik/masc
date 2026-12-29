let installed checkpoint installation =
  match Keeper_checkpoint_store.require_confirmed_installation installation with
  | Ok _installed_ref -> Ok checkpoint
  | Error (Keeper_checkpoint_store.Installed _) ->
    Error "approval input checkpoint durability could not be confirmed"
  | Error (Keeper_checkpoint_store.Not_installed _) ->
    Error "approval input checkpoint was not installed; canonical history remains authoritative"

let candidate ~co_inputs ~identity ~message (checkpoint : Agent_core.Checkpoint.t) =
  (* Close interruption evidence before appending a new User message, retaining
     provider request/result adjacency across crash recovery. *)
  match Keeper_transcript_unit.close_open_cycles checkpoint.messages with
  | Error error -> Error (Keeper_transcript_unit.show_structural_error error)
  | Ok closure ->
    let checkpoint = { checkpoint with messages = closure.messages } in
    List.fold_left
      (fun result (identity, message) ->
        Result.bind result (fun checkpoint ->
          match Keeper_approval_input_admission.prepare ~identity ~message checkpoint with
          | Ok (Admission_new checkpoint | Admission_resume checkpoint) -> Ok checkpoint
          | Error error -> Error (Keeper_approval_input_admission.error_to_string error)))
      (Ok checkpoint) ((identity, message) :: co_inputs)

let admit ?(co_inputs = []) ~keeper_name ~session_dir ~identity ~message history =
  let held = Keeper_turn_history.checkpoint history in
  match Keeper_checkpoint_store.load_agent_core_exact_snapshot
          ~session_dir ~session_id:held.Agent_core.Checkpoint.session_id with
  | Ok source ->
    let current =
      { (Keeper_checkpoint_store.exact_snapshot_checkpoint source) with
        system_prompt = held.system_prompt }
    in
    (match candidate ~co_inputs ~identity ~message current with
     | Error _ as error -> error
     | Ok checkpoint ->
       Keeper_checkpoint_store.save_agent_core_over_snapshot
         ~keeper_name ~session_dir ~source
         ~boundary:Agent_core.Checkpoint_objects.Turn_continues checkpoint
       |> installed checkpoint)
  | Error Keeper_checkpoint_store.Ref_not_found ->
    (match history with
     | Keeper_turn_history.Tail (_ : Keeper_checkpoint_store.tail) ->
       (* The messages before the tail were in the head that is gone, so the
          tail alone would be saved as if it were the whole history. *)
       Error "approval input has only the end of a history that is no longer stored"
     | Keeper_turn_history.Full checkpoint ->
       (match candidate ~co_inputs ~identity ~message checkpoint with
        | Error _ as error -> error
        | Ok checkpoint ->
          Keeper_checkpoint_store.save_agent_core_if_absent ~keeper_name ~session_dir
            ~boundary:Agent_core.Checkpoint_objects.Turn_continues checkpoint
          |> installed checkpoint))
  | Error (Keeper_checkpoint_store.Ref_read_failed _)
  | Error (Keeper_checkpoint_store.Ref_identity_invalid _)
  | Error (Keeper_checkpoint_store.Ref_session_mismatch _)
  | Error (Keeper_checkpoint_store.Ref_lock_failed _) -> Error "approval input could not read authoritative checkpoint identity"
