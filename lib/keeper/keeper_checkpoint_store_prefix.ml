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
  | Prefix_unencodable of Agent_core.Error.t

let prefix_error_to_string = function
  | Prefix_not_proven -> "the tail does not begin with the messages its read proved"
  | Prefix_unreadable error -> checkpoint_ref_load_error_to_string error
  | Prefix_unencodable error -> Agent_core.Error.to_string error

let same_chain (left : Objects.chain) (right : Objects.chain) = String.equal (left :> string) (right :> string)

let rec take count = function
  | message :: messages when count > 0 -> message :: take (count - 1) messages
  | [] | (_ : Agent_core.Types.message) :: _ -> []

(* The chain the proven head's stored bytes give at [messages]. Objects are
   read under the session lock, as a load reads them. *)
let stored_chain_at ~session_dir proof messages =
  match
    with_session_lock ~session_dir (fun session_dir ->
      offload_checkpoint_cpu (fun () ->
        Objects.chain_at ~read_object:(Keeper_checkpoint_object_store.read ~session_dir) proof messages))
  with
  | Error detail -> Error (Prefix_unreadable (Ref_lock_failed detail))
  | Ok (Ok chain) -> Ok chain
  | Ok (Error (Objects.Position_outside _)) -> Error Prefix_not_proven
  | Ok (Error (Objects.Chain_unreadable error)) ->
    Error (Prefix_unreadable (Ref_read_failed (classify_objects_error error)))

let fresh_chain ?from messages =
  offload_checkpoint_cpu (fun () -> Objects.chain_of_messages ?from messages)
  |> Result.map_error (fun error -> Prefix_unencodable error)

(* Equal stored bytes are the same messages. A head written by a save of a
   value holds this build's encoding of it, which bytes another build wrote
   need not be: a proof over stored bytes that disagrees is decided by this
   build's encoding of the same messages, as [confirm_proof] decides a
   digest. *)
let decide ~session_dir proof ~messages ~chain ~fresh =
  let ( let* ) = Result.bind in
  let* stored = stored_chain_at ~session_dir proof messages in
  if same_chain stored chain
  then Ok true
  else
    match Objects.proof_encoding proof with
    | Objects.Encoded_by_this_build -> Ok false
    | Objects.Stored_bytes -> Result.map (same_chain chain) (fresh ())

let value_begins_with ~session_dir (checkpoint : Agent_core.Checkpoint.t) ~messages ~chain =
  if messages > List.length checkpoint.messages
  then Ok false
  else (
    let fresh () = fresh_chain (take messages checkpoint.messages) in
    match
      find_turn_proof
        ~canonical_path:(agent_core_checkpoint_path ~session_dir ~session_id:checkpoint.session_id)
    with
    | Some proof when Objects.covers proof checkpoint && messages <= Objects.proof_message_count proof ->
      decide ~session_dir proof ~messages ~chain ~fresh
    | Some _ | None -> Result.map (same_chain chain) (fresh ()))

let tail_begins_with ~session_dir (tail : tail) ~messages ~chain =
  let base = tail.base.Objects.base_messages in
  if messages > base + List.length tail.checkpoint.messages
  then Ok false
  else if not (Objects.covers tail.proof tail.checkpoint) || messages > Objects.proof_message_count tail.proof
  then Error Prefix_not_proven
  else if messages <= base
  then Result.map (same_chain chain) (stored_chain_at ~session_dir tail.proof messages)
  else
    decide ~session_dir tail.proof ~messages ~chain ~fresh:(fun () ->
      fresh_chain ~from:tail.base.Objects.base_chain (take (messages - base) tail.checkpoint.messages))
