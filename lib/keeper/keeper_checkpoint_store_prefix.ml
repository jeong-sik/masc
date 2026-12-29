module Objects = Agent_core.Checkpoint_objects
open Keeper_checkpoint_store_history_files
open Keeper_checkpoint_store_decode
open Keeper_checkpoint_store_proofs
open Keeper_checkpoint_store_load
open Keeper_checkpoint_store_session
open Keeper_checkpoint_store_ref_errors

type prefix_error =
  | Prefix_not_proven
  | Prefix_unreadable of checkpoint_ref_load_error

let prefix_error_to_string = function
  | Prefix_not_proven -> "the tail does not begin with the messages its read proved"
  | Prefix_unreadable error -> checkpoint_ref_load_error_to_string error

let same_chain (left : Objects.chain) (right : Objects.chain) = String.equal (left :> string) (right :> string)

(* Whether the proven head's stored bytes give [chain] at [messages]. Objects
   are read under the session lock, as a load reads them. *)
let stored_chain_is ~session_dir proof ~messages ~chain =
  match
    with_session_lock ~session_dir (fun session_dir ->
      offload_checkpoint_cpu (fun () ->
        Objects.chain_at ~read_object:(Keeper_checkpoint_object_store.read ~session_dir) proof messages))
  with
  | Error detail -> Error (Ref_lock_failed detail)
  | Ok (Ok stored) -> Ok (same_chain stored chain)
  | Ok (Error (Objects.Position_outside _)) -> Ok false
  | Ok (Error (Objects.Chain_unreadable error)) -> Error (Ref_read_failed (classify_objects_error error))

let shown_by_stored_chain ~session_dir proof ~messages ~chain =
  stored_chain_is ~session_dir proof ~messages ~chain
  |> Result.map_error (fun error -> Prefix_unreadable error)

let whole_history_proof ~session_dir (checkpoint : Agent_core.Checkpoint.t) =
  match
    find_turn_proof
      ~canonical_path:(agent_core_checkpoint_path ~session_dir ~session_id:checkpoint.session_id)
  with
  | Some proof when (Objects.proof_base proof).Objects.base_messages = 0 -> Some proof
  | Some _ | None -> None

let value_shows_prefix ~session_dir (checkpoint : Agent_core.Checkpoint.t) ~messages ~chain =
  if messages > List.length checkpoint.messages
  then Ok false
  else
    match whole_history_proof ~session_dir checkpoint with
    | Some proof
      when Objects.covers proof checkpoint && messages <= Objects.proof_message_count proof ->
      shown_by_stored_chain ~session_dir proof ~messages ~chain
    | Some _ | None -> Ok false

let snapshot_shows_prefix ~session_dir
      (snapshot : Keeper_checkpoint_store_exact_snapshot.exact_checkpoint_snapshot) ~messages ~chain =
  match snapshot.proof with
  | Some proof when messages <= Objects.proof_message_count proof ->
    shown_by_stored_chain ~session_dir proof ~messages ~chain
  | Some _ | None -> Ok false

let tail_shows_prefix ~session_dir (tail : tail) ~messages ~chain =
  if not (Objects.covers tail.proof tail.checkpoint)
  then Error Prefix_not_proven
  else if messages > Objects.proof_message_count tail.proof
  then Ok false
  else shown_by_stored_chain ~session_dir tail.proof ~messages ~chain

type before_base_error =
  | Before_base_unreadable of checkpoint_load_error
  | Base_chain_unreadable of checkpoint_ref_load_error
  | Base_moved

let before_base_error_to_string = function
  | Before_base_unreadable error -> checkpoint_load_error_to_string error
  | Base_chain_unreadable error -> checkpoint_ref_load_error_to_string error
  | Base_moved ->
    "the stored head no longer begins with the messages the tail was read after"

(* The whole head is decoded and its first [base_messages] kept: the
   compaction producers that read it are rare, and a read from the front to
   a base has no cheaper route. The read's proof stays here, so the turn's
   proof for its next save is untouched. *)
let load_agent_core_before_base ~session_dir ~session_id ~(base : Objects.tail_base) =
  if base.base_messages = 0
  then Ok []
  else
    match load_agent_core_proven ~session_dir ~session_id with
    | Error error -> Error (Before_base_unreadable error)
    | Ok (checkpoint, proof) ->
      (match
         stored_chain_is ~session_dir proof ~messages:base.base_messages ~chain:base.base_chain
       with
       | Error error -> Error (Base_chain_unreadable error)
       | Ok false -> Error Base_moved
       | Ok true ->
         Ok (List.filteri (fun index (_ : Agent_core.Types.message) -> index < base.base_messages)
               checkpoint.Agent_core.Checkpoint.messages))
