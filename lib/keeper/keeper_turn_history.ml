type t =
  | Full of Agent_core.Checkpoint.t
  | Tail of Keeper_checkpoint_store.tail

let checkpoint = function
  | Full checkpoint -> checkpoint
  | Tail tail -> tail.Keeper_checkpoint_store.checkpoint

let first_message = function
  | Full _ -> 0
  | Tail tail -> tail.Keeper_checkpoint_store.base.Agent_core.Checkpoint_objects.base_messages

module Objects = Agent_core.Checkpoint_objects

(* The stored history a turn read: [checkpoint] as the turn holds it, the
   base its first message follows, and the proof of what was read, taken
   while the turn's kept proof is still that read's. *)
type read =
  { session_dir : string
  ; checkpoint : Agent_core.Checkpoint.t
  ; base : Objects.tail_base
  ; proof : Objects.proof option
  }

type front =
  | Starts_whole
  | Read of read

let starts_whole = Starts_whole

let front ~session_dir = function
  | Full checkpoint ->
    Read
      { session_dir
      ; checkpoint
      ; base = Objects.whole
      ; proof = Keeper_checkpoint_store.whole_history_proof ~session_dir checkpoint
      }
  | Tail { Keeper_checkpoint_store.checkpoint; base; proof } ->
    Read { session_dir; checkpoint; base; proof = Some proof }

let front_first_message = function
  | Starts_whole -> 0
  | Read { base; _ } -> base.Objects.base_messages

let whole front messages =
  match front with
  | Starts_whole -> Ok messages
  | Read { session_dir; checkpoint; base; proof = _ } ->
    Keeper_checkpoint_store.load_agent_core_before_base ~session_dir
      ~session_id:checkpoint.Agent_core.Checkpoint.session_id ~base
    |> Result.map (function
      | [] -> messages
      | _ :: _ as before -> before @ messages)

let whole_for_eviction front messages eviction =
  match front_first_message front with
  | 0 -> Ok (messages, eviction)
  | first_message ->
    (match whole front messages with
     | Error error -> Error (Keeper_checkpoint_store.before_base_error_to_string error)
     | Ok whole ->
       Keeper_compaction_atom.eviction_in_whole ~first_message ~part:messages ~whole eviction
       |> Result.map (fun eviction -> whole, eviction))

let stored_and_after = function
  | Starts_whole -> None
  | Read { checkpoint; base; proof; session_dir = _ } ->
    (match Option.bind proof (fun proof -> Objects.messages_after proof checkpoint) with
     | Some (_ : Objects.tail_base * Agent_core.Types.message list) as read -> read
     | None -> Some (base, checkpoint.Agent_core.Checkpoint.messages))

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
