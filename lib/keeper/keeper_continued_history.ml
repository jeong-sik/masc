module Store = Keeper_checkpoint_store
module History = Keeper_turn_history
module Snapshot = Keeper_repetition_snapshot

type t =
  { source : History.snapshot
  ; checkpoint : Agent_core.Checkpoint.t
  ; scope_was_active : bool
  }

type refusal =
  | Current_unavailable of Store.checkpoint_ref_load_error
  | Stopped_at_unavailable of Store.checkpoint_cas_error
  | Not_continued
  | Scope_unrestored of Snapshot.error

let continued_whole ~session_dir ~stopped_in ~stopped_at whole =
  match
    Store.continues_retained ~session_dir whole ~retained_session_dir:stopped_in stopped_at
  with
  | Ok true -> Ok (History.Full_snapshot whole)
  | Ok false -> Error Not_continued
  | Error error -> Error (Stopped_at_unavailable error)
;;

(* The end alone shows only what its stored chain shows. Another build's bytes
   give other chains for the same messages, so what it does not show is read
   whole. *)
let continued ~session_dir ~session_id ~from ~stopped_in ~(stopped_at : Store.retained_head) =
  let open Result.Syntax in
  let unavailable result = Result.map_error (fun error -> Current_unavailable error) result in
  let* source = History.load_snapshot ~session_dir ~session_id ~from:(from ()) |> unavailable in
  match source with
  | History.Full_snapshot whole -> continued_whole ~session_dir ~stopped_in ~stopped_at whole
  | History.Tail_snapshot tail ->
    (match
       Store.tail_shows_prefix ~session_dir (Store.exact_tail_snapshot_tail tail)
         ~messages:stopped_at.retained_messages ~chain:stopped_at.retained_chain
     with
     | Ok true -> Ok source
     | Ok false | Error (_ : Store.prefix_error) ->
       let* whole = Store.load_agent_core_exact_snapshot ~session_dir ~session_id |> unavailable in
       continued_whole ~session_dir ~stopped_in ~stopped_at whole)
;;

let restore_scope ~operation_id ~scope:source (checkpoint : Agent_core.Checkpoint.t) =
  let open Result.Syntax in
  let operation = Keeper_execution_scope_id.direct_operation operation_id in
  let* target = Keeper_repetition_scope.load checkpoint.context in
  let+ frame = Snapshot.restore_scope ~scope:operation ~source ~target in
  let context = Agent_core.Context.copy checkpoint.context ~eio:true in
  Keeper_repetition_scope.save context frame;
  let was_active =
    match Snapshot.active target with
    | Some active -> Keeper_execution_scope_id.equal active operation
    | None -> false
  in
  { checkpoint with context }, was_active
;;

let read ~session_dir ~session_id ~from ~operation_id ~stopped_in ~stopped_at ~scope =
  let open Result.Syntax in
  let* source = continued ~session_dir ~session_id ~from ~stopped_in ~stopped_at in
  let+ checkpoint, scope_was_active =
    History.checkpoint (History.snapshot_history source)
    |> restore_scope ~operation_id ~scope
    |> Result.map_error (fun error -> Scope_unrestored error)
  in
  { source; checkpoint; scope_was_active }
;;

let install_with_reference ~keeper_name ~session_dir ~adds { source; checkpoint; scope_was_active = _ } =
  History.install_over_snapshot ~keeper_name ~session_dir
    ~boundary:Agent_core.Checkpoint_objects.Turn_continues source
    { checkpoint with messages = checkpoint.messages @ adds }
;;

let install ~keeper_name ~session_dir ~adds continued =
  install_with_reference ~keeper_name ~session_dir ~adds continued |> Result.map fst
;;
