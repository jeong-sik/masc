module Current = Keeper_memory_os_current_types
module Digest = Agent_core.Checkpoint_objects
module Effects = Librarian_effects
module Log = Librarian_log

let digest snapshot =
  Digest.digest_of_bytes (Keeper_memory_os_snapshot_codec.snapshot_bytes snapshot)
;;

let first_revision = 1

let empty ~at ~turn_log : Current.t =
  { revision = first_revision
  ; updated_at = at
  ; source = { kind = Librarian; trace_id = Keeper_turn_log.Log_id.to_string turn_log }
  ; facts = []
  ; change = { added = []; removed = []; retained = 0; invalidated = [] }
  }
;;

type next =
  | Unchanged
  | Rewritten of
      { snapshot : Current.t
      ; bytes : string
      }

type refusal =
  | Revision_exhausted
  | Revision_not_next of
      { snapshot : int
      ; line : int
      }
  | Facts_inconsistent of string
  | Not_encodable of string

let checked_bytes snapshot =
  let module Codec = Keeper_memory_os_snapshot_codec in
  try
    let bytes = Codec.snapshot_bytes snapshot in
    match Codec.of_json (Yojson.Safe.from_string bytes) with
    | Ok _ -> Ok bytes
    | Error e -> Error (Not_encodable (Codec.snapshot_rejection_to_string e))
  with
  | Invalid_argument detail | Yojson.Json_error detail -> Error (Not_encodable detail)
;;

let prepare ~(previous : Current.t) ~at ~(effects : Effects.t) ~source =
  let ( let* ) = Result.bind in
  let* revision =
    Librarian_delivery_laws.number_after Int.max_int previous.revision
    |> Option.to_result ~none:Revision_exhausted
  in
  let facts = Effects.apply ~at previous.facts effects in
  let invalidated =
    List.filter_map
      (fun (fact, (removal : Effects.removal)) ->
         match removal with
         | Support_lost { missing } -> Some { Current.fact; missing_premise_ids = missing }
         | Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _ ->
           None)
      effects.removed
  in
  match
    Keeper_memory_os_support_core.compute_change ~previous:previous.facts ~next:facts ~invalidated
  with
  | Error detail -> Error (Facts_inconsistent detail)
  | Ok change ->
    let snapshot : Current.t =
      { revision; updated_at = at; source; facts; change }
    in
    let* bytes = checked_bytes snapshot in
    Ok (Rewritten { snapshot; bytes })
;;

(* Computing the change already encodes fact payloads. A malformed
   effect must be rejected even if it fails before the final encoding. *)
let rewritten ~previous ~at ~effects ~source =
  try prepare ~previous ~at ~effects ~source with
  | Invalid_argument detail | Yojson.Json_error detail -> Error (Not_encodable detail)
;;

let changes_facts = Librarian_rewrite.changes_facts

let next ~previous ~at cause effects =
  match Librarian_rewrite.source cause effects with
  | None -> Ok Unchanged
  | Some source -> rewritten ~previous ~at ~effects ~source
;;

let after ~(previous : Current.t) (commit : Log.commit) =
  match next ~previous ~at:commit.at commit.cause commit.effects with
  | Ok (Rewritten { snapshot; bytes = (_ : string) })
    when not (Int.equal snapshot.revision commit.revision) ->
    Error (Revision_not_next { snapshot = previous.revision; line = commit.revision })
  | (Ok (Rewritten _ | Unchanged) | Error (_ : refusal)) as result -> result
;;
