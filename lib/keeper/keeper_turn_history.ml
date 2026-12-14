type t =
  | Full of Agent_core.Checkpoint.t
  | Tail of Keeper_checkpoint_store.tail

let checkpoint = function
  | Full checkpoint -> checkpoint
  | Tail tail -> tail.Keeper_checkpoint_store.checkpoint

let first_message = function
  | Full _ -> 0
  | Tail tail -> tail.Keeper_checkpoint_store.base.Agent_core.Checkpoint_objects.base_messages

type front =
  | Starts_whole
  | After_base of
      { session_dir : string
      ; session_id : string
      ; base : Agent_core.Checkpoint_objects.tail_base
      }

let starts_whole = Starts_whole

let front ~session_dir = function
  | Full _ -> Starts_whole
  | Tail tail ->
    After_base
      { session_dir
      ; session_id = tail.Keeper_checkpoint_store.checkpoint.Agent_core.Checkpoint.session_id
      ; base = tail.Keeper_checkpoint_store.base
      }

let front_first_message = function
  | Starts_whole -> 0
  | After_base { base; session_dir = _; session_id = _ } ->
    base.Agent_core.Checkpoint_objects.base_messages

let whole front messages =
  match front with
  | Starts_whole -> Ok messages
  | After_base { session_dir; session_id; base } ->
    Keeper_checkpoint_store.load_agent_core_before_base ~session_dir ~session_id ~base
    |> Result.map (fun before -> before @ messages)

let whole_for_eviction front messages eviction =
  match front with
  | Starts_whole -> Ok (messages, eviction)
  | After_base _ ->
    (match whole front messages with
     | Error error -> Error (Keeper_checkpoint_store.before_base_error_to_string error)
     | Ok whole ->
       Keeper_compaction_atom.eviction_in_whole ~first_message:(front_first_message front)
         ~part:messages ~whole eviction
       |> Result.map (fun eviction -> whole, eviction))

let with_checkpoint t checkpoint =
  match t with
  | Full _ -> Full checkpoint
  | Tail tail -> Tail (Keeper_checkpoint_store.tail_with_checkpoint tail checkpoint)

let as_saved t stored written =
  match t with
  | Full _ -> Full stored
  | Tail tail -> Tail (Keeper_checkpoint_store.tail_as_saved tail stored written)

let shows_prefix ~session_dir t ~messages ~chain =
  match t with
  | Full checkpoint -> Keeper_checkpoint_store.value_shows_prefix ~session_dir checkpoint ~messages ~chain
  | Tail tail -> Keeper_checkpoint_store.tail_shows_prefix ~session_dir tail ~messages ~chain

let save ~keeper_name ~session_dir ~history_retained ~boundary = function
  | Full checkpoint ->
    Keeper_checkpoint_store.save_agent_core_for_keeper ~keeper_name ~session_dir
      ~history_retained ~boundary checkpoint
  | Tail tail ->
    Keeper_checkpoint_store.save_agent_core_tail_for_keeper ~keeper_name ~session_dir
      ~history_retained ~boundary tail

module Store = Keeper_checkpoint_store

type snapshot =
  | Full_snapshot of Store.exact_checkpoint_snapshot
  | Tail_snapshot of Store.exact_tail_snapshot

type snapshot_error =
  | Reference_failed of Store.checkpoint_ref_load_error
  | Tail_not_proven

let snapshot_error_to_string = function
  | Reference_failed error -> Store.checkpoint_ref_load_error_to_string error
  | Tail_not_proven -> Store.tail_reference_error_to_string Store.Tail_not_proven

let exact_snapshot ~expected_session_id = function
  | Full checkpoint ->
    Store.exact_snapshot_of_value ~expected_session_id checkpoint
    |> Result.map (fun snapshot -> Full_snapshot snapshot)
    |> Result.map_error (fun error -> Reference_failed error)
  | Tail tail ->
    Store.exact_snapshot_of_tail ~expected_session_id tail
    |> Result.map (fun snapshot -> Tail_snapshot snapshot)
    |> Result.map_error (function
      | Store.Tail_not_proven -> Tail_not_proven
      | Store.Tail_reference_failed error -> Reference_failed error)

let snapshot_reference = function
  | Full_snapshot snapshot -> Store.exact_snapshot_reference snapshot
  | Tail_snapshot snapshot -> Store.exact_tail_snapshot_reference snapshot

let snapshot_history = function
  | Full_snapshot snapshot -> Full (Store.exact_snapshot_checkpoint snapshot)
  | Tail_snapshot snapshot -> Tail (Store.exact_tail_snapshot_tail snapshot)

let retain ~session_dir = function
  | Full_snapshot snapshot -> Store.retain_exact_snapshot ~session_dir snapshot
  | Tail_snapshot snapshot -> Store.retain_exact_tail_snapshot ~session_dir snapshot

let persist ~session_dir = function
  | Full_snapshot snapshot -> Store.persist_exact_snapshot ~session_dir snapshot
  | Tail_snapshot snapshot -> Store.persist_exact_tail_snapshot ~session_dir snapshot
