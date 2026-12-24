module Actor = Keeper_owner_actor
module Store = Keeper_owner_store

(* The first input of a Keeper that is being created: registered in the
   operation store before its metadata is published. *)
let register_initial_input (a : Actor.t) command seed =
  Actor.unless_leaving a (fun () ->
    let open Result.Syntax in
    let* meta = match command, Actor.meta a, Actor.turn_in_flight a with
      | Keeper_owner_reducer.Create meta, None, None -> Ok meta
      | ( Keeper_owner_reducer.Create _ | Pause _ | Resume _ | Reset_latch _ | Retain_shutdown_latch _
        | Update_profile _ | Delete_if_snapshot _ | Commit_turn_runtime _ | Allocate_turn _
        | Set_current_task _ ), (Some _ | None), (Some _ | None) ->
        Actor.refuse "initial input creation requires an empty idle Owner" in
    let* () = Store.reopen_if_missing a in
    let* reference =
      match Keeper_input_birth.validate ~session_root:a.session_root
          ~keeper_name:(Actor.keeper_name a) ~meta seed with
      | Ok reference -> Ok reference
      | Error cause -> Actor.refuse (Keeper_input_birth.error_to_string cause) in
    let* installed = Store.write a ~label:"register created trace input" (fun store ->
      Keeper_chat_input_checkpoint.register_created_input_checkpoint store ~checkpoint:reference) in
    match installed with
    | Keeper_chat_input_checkpoint.Input_checkpoint_updated -> Ok ()
    | Input_checkpoint_source_changed _ ->
      Actor.refuse "created trace input already names another checkpoint")
;;

let prepare_operation_store a command initial_input =
  match initial_input, command, Actor.meta a with
  | Some seed, _, (Some _ | None) -> register_initial_input a command seed
  | None, Keeper_owner_reducer.Create _, None -> Store.reopen_if_missing a
  | None, Keeper_owner_reducer.Create _, Some _
  | None, ( Keeper_owner_reducer.Pause _ | Resume _ | Reset_latch _ | Retain_shutdown_latch _
          | Update_profile _ | Delete_if_snapshot _ | Commit_turn_runtime _ | Allocate_turn _
          | Set_current_task _ ), (Some _ | None) -> Ok ()
;;

let commit (a : Actor.t) command initial_input =
  let open Result.Syntax in
  match a.metadata_error with
  | Some fault ->
    (* The metadata snapshot store is fenced until a restart. An
       operation-store fault never reaches here: it no longer blocks a
       metadata commit. *)
    Error (Keeper_owner_error.Store_fenced (Store.metadata_fault_detail fault))
  | None ->
    let* () = prepare_operation_store a command initial_input in
    (* A fenced operation store must not block a metadata commit; try
       to reopen it opportunistically so a chat child can start after
       the commit, but do not gate the commit on the result. *)
    (* fire-and-forget: the reopen's result is not read. *)
    ignore (Store.recover a : (unit, Keeper_owner_error.error) result);
    let* transition =
      Keeper_owner_reducer.apply_meta a.state command
      |> Result.map_error (fun error -> Keeper_owner_error.Reducer_rejected error) in
    Store.commit_metadata a transition
;;

let apply (a : Actor.t) command initial_input ~answer =
  let previous = Actor.meta a in
  match commit a command initial_input with
  | Error error -> answer (Error error)
  | Ok () ->
    let current = Actor.meta a in
    answer (Ok current);
    if Keeper_fork_order.lifetime_changed previous current
       && (Actor.inventory a).Keeper_operation_inventory.queued_count > 0 then
      ignore (Store.write a ~label:"recheck channel predecessors" (fun _ -> Ok ())
        : (unit, Keeper_owner_error.error) result);
    Keeper_owner_slot.start_next_turn a
;;
