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
module Store = Keeper_checkpoint_store

(* Whether the tail reads as the whole history's end does. Its first message
   has to open an atom, or it would head an atom the whole history gives to a
   message before it, and every later atom would be off by one. It has to
   name its turn, or a compaction name would count the turn's atoms from the
   wrong one. A closed message has to be in it, for the last turn's end to
   have something of the history before it. And its transcript has to parse on
   its own: a tool result whose request is before the tail would refuse every
   turn that reads it, and a break the whole history has too is judged on the
   whole history, as it was. *)
let reads_as_the_end_of_the_whole (tail : Store.tail) =
  match tail.checkpoint.messages with
  | [] -> false
  | first :: _ as messages ->
    tail.base.base_messages < Objects.proof_closed_message_count tail.proof
    && Runtime_model_input_tail_window.opens_atom first
    && Option.is_some (Keeper_turn_ref_metadata.turn_of_message first)
    && Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Result.is_ok (Keeper_transcript_unit.validate messages))

(* A boundary that cannot start a tail gives way to an earlier one. Each step
   back doubles, so a run of such boundaries costs a few reads and ends at
   message 0, the whole history. *)
let read_back ~whole ~(tail : from:int -> (Store.tail, _) result) ~from =
  let rec read_from ~step from =
    if from <= 0
    then whole () |> Result.map (fun checkpoint -> Full checkpoint)
    else (
      match tail ~from with
      | Error error -> Error error
      | Ok tail when tail.base.base_messages = 0 -> Ok (Full tail.checkpoint)
      | Ok tail when reads_as_the_end_of_the_whole tail -> Ok (Tail tail)
      | Ok tail -> read_from ~step:(2 * step) (tail.base.base_messages - step))
  in
  read_from ~step:1 from

let load ~keeper_name ~session_dir ~session_id ~from =
  read_back ~from
    ~whole:(fun () -> Store.load_agent_core_for_save ~keeper_name ~session_dir ~session_id)
    ~tail:(Store.load_agent_core_tail_for_save ~keeper_name ~session_dir ~session_id)

let load_retained ~session_dir ~reference ~from =
  read_back ~from
    ~whole:(fun () ->
      Store.load_retained_exact_snapshot ~session_dir ~reference
      |> Result.map Store.exact_snapshot_checkpoint)
    ~tail:(Store.load_retained_tail ~session_dir ~reference)

let with_checkpoint t checkpoint =
  match t with
  | Full _ -> Full checkpoint
  | Tail tail -> Tail (Keeper_checkpoint_store.tail_with_checkpoint tail checkpoint)

let from_message_zero t ~(whole : Agent_core.Checkpoint.t) messages =
  match first_message t with
  | 0 -> messages
  | first_message -> List.take first_message whole.messages @ messages

let base = function
  | Full _ -> Objects.whole
  | Tail tail -> tail.Store.base

(* The stored history a turn read, as the turn holds it, and the proof of
   what was read, taken while the turn's kept proof is still that read's. *)
type read =
  { session_dir : string
  ; history : t
  ; proof : Objects.proof option
  }

type front =
  | Starts_whole
  | Read of read

let starts_whole = Starts_whole

let front ~session_dir history =
  let proof =
    match history with
    | Full checkpoint -> Keeper_checkpoint_store.whole_history_proof ~session_dir checkpoint
    | Tail tail -> Some tail.proof
  in
  Read { session_dir; history; proof }

let front_first_message = function
  | Starts_whole -> 0
  | Read { history; _ } -> first_message history

let on_front front checkpoint =
  match front with
  | Starts_whole -> Full checkpoint
  | Read { history; _ } -> with_checkpoint history checkpoint

(* The messages the tail's read returned are put back for their equals in
   [messages]: a decode of the same history holds other values, and the read's
   proof covers only its own ({!Store.exact_snapshot_of_tail}). *)
let from_front front ~first_message:starts messages =
  let first_message = front_first_message front in
  if starts > first_message
  then None
  else (
    let messages = List.drop (first_message - starts) messages in
    match front with
    | Starts_whole | Read { history = Full _; _ } -> Some messages
    | Read { history = Tail tail; _ } ->
      let read =
        List.take (Objects.proof_message_count tail.proof - first_message) tail.checkpoint.messages
      in
      (match List_util.strip_prefix ~equal:( = ) read messages with
       | Some after -> Some (read @ after)
       | None when List_util.is_prefix ~equal:( = ) messages read ->
         Some (List.take (List.length messages) read)
       | None -> None))

let whole front messages =
  match front with
  | Starts_whole -> Ok messages
  | Read { session_dir; history; proof = _ } ->
    Keeper_checkpoint_store.load_agent_core_before_base ~session_dir
      ~session_id:(checkpoint history).Agent_core.Checkpoint.session_id ~base:(base history)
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
  | Read { history; proof; session_dir = _ } ->
    let checkpoint = checkpoint history in
    (match Option.bind proof (fun proof -> Objects.messages_after proof checkpoint) with
     | Some (_ : Objects.tail_base * Agent_core.Types.message list) as read -> read
     | None -> Some (base history, checkpoint.Agent_core.Checkpoint.messages))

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

let save_over_snapshot ~keeper_name ~session_dir ~boundary snapshot checkpoint =
  match snapshot with
  | Full_snapshot source ->
    Store.save_agent_core_over_snapshot ~keeper_name ~session_dir ~source ~boundary checkpoint
  | Tail_snapshot source ->
    Store.save_agent_core_tail_over_snapshot ~keeper_name ~session_dir ~source ~boundary checkpoint

let retain ~session_dir = function
  | Full_snapshot snapshot -> Store.retain_exact_snapshot ~session_dir snapshot
  | Tail_snapshot snapshot -> Store.retain_exact_tail_snapshot ~session_dir snapshot

let persist ~session_dir = function
  | Full_snapshot snapshot -> Store.persist_exact_snapshot ~session_dir snapshot
  | Tail_snapshot snapshot -> Store.persist_exact_tail_snapshot ~session_dir snapshot
