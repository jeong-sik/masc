module String_map = Map.Make (String)
open Keeper_checkpoint_store_summary

(* The Keeper a proof belongs to: the session root its traces live under, as
   resolved, and its registry name. A checkpoint's [agent_name] is the
   runtime the turn ran on ("agent_core-<runtime>"), which Keepers share, so
   the save and the load name the Keeper. *)
type owner =
  { session_root : string
  ; keeper : string
  }

type kept =
  { owner : owner
  ; proof : Agent_core.Checkpoint_objects.proof
  }

let same_owner left right =
  String.equal left.session_root right.session_root && String.equal left.keeper right.keeper
;;

(* Resolved canonical path ([summary_key], [<session root>/<trace>/<trace>.json])
   to its proof. An immutable map swapped by compare-and-set: saves and loads
   run on Eio fibers and pool domains. *)
let proofs : kept String_map.t Atomic.t = Atomic.make String_map.empty

let rec update f =
  let current = Atomic.get proofs in
  if not (Atomic.compare_and_set proofs current (f current)) then update f
;;

let find_turn_proof ~canonical_path =
  match summary_key canonical_path with
  | None -> None
  | Some key -> Option.map (fun kept -> kept.proof) (String_map.find_opt key (Atomic.get proofs))
;;

let with_kept_encoding ~canonical_path proof =
  match find_turn_proof ~canonical_path with
  | Some kept -> Agent_core.Checkpoint_objects.with_encoding_of ~confirmed:kept proof
  | None -> proof
;;

let kept_proofs () =
  String_map.fold (fun (_ : string) kept held -> kept.proof :: held) (Atomic.get proofs) []
  |> List.stable_sort (fun left right ->
    Int.compare
      (Agent_core.Checkpoint_objects.proof_message_count right)
      (Agent_core.Checkpoint_objects.proof_message_count left))
;;

let confirm_kept_proof ~was confirmed =
  update (String_map.map (fun kept -> if kept.proof == was then { kept with proof = confirmed } else kept))
;;

let keep_turn_proof ~canonical_path ~keeper_name proof =
  match summary_key canonical_path with
  | None -> ()
  | Some key ->
    let owner =
      { session_root = Filename.dirname (Filename.dirname key); keeper = keeper_name }
    in
    update (fun kept ->
      String_map.add key { owner; proof }
        (String_map.filter (fun (_ : string) other -> not (same_owner other.owner owner)) kept))
;;

let forget_turn_proofs ~session_root ~keeper_name =
  let forgets =
    match resolve_session_root session_root with
    | Ok resolved ->
      same_owner { session_root = resolved; keeper = keeper_name }
    | Error error ->
      (* A root that no longer resolves cannot name its proofs' keys, so
         every proof of this Keeper name goes. One dropped for the same name
         in another workspace costs that workspace's next save a full plan. *)
      Log.Keeper.warn
        "checkpoint proofs: cannot resolve %s; forgetting every proof of keeper=%s: %s"
        session_root keeper_name (Unix.error_message error);
      fun owner -> String.equal owner.keeper keeper_name
  in
  update (String_map.filter (fun (_ : string) kept -> not (forgets kept.owner)))
;;
