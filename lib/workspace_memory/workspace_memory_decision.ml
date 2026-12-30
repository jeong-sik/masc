module Ledger = Workspace_memory_ledger
module Request = Workspace_memory_request

module Shape = Argument_shape

(* A kind must have a possible target in this exact frame. Resolving the
   target and checking that all groups agree still belongs to the decoder
   and ledger, including when a transport only promises JSON syntax. *)
let actions batch =
  let can_pair = match Request.selected_ids batch with
    | _ :: _ :: _ -> true
    | [] | [_] -> false
  in
  let available = function
    | `Join_claim -> not (List.is_empty (Request.claim_ids batch))
    | `Join_conflict -> not (List.is_empty (Request.conflict_ids batch))
    | `Join_new_claim | `Join_new_conflict | `Create_conflict -> can_pair
    | `Create_claim | `Exclude -> true
  in
  [ "join_claim", `Join_claim
  ; "create_claim", `Create_claim
  ; "join_new_claim", `Join_new_claim
  ; "join_conflict", `Join_conflict
  ; "create_conflict", `Create_conflict
  ; "join_new_conflict", `Join_new_conflict
  ; "exclude", `Exclude ]
  |> List.filter (fun (_, action) -> available action)
;;

module String_map = Map.Make (String)

let local_map pairs =
  List.fold_left (fun map (local, value) -> String_map.add local value map) String_map.empty pairs

let resolve batch rows =
  let open Result.Syntax in
  let selected = Request.selected_ids batch in
  let facts = local_map (List.map (fun (id, (pending : Ledger.pending_fact)) -> id, pending.fact) selected) in
  let claims = local_map (Request.claim_ids batch) in
  let conflicts = local_map (Request.conflict_ids batch) in
  let parse (id, kind, value) =
    let* fact = match String_map.find_opt id facts with
      | Some fact -> Ok fact
      | None -> Error ("workspace curator named a fact outside the selected batch: " ^ id) in
    let shown what entries = match String_map.find_opt value entries with
      | Some ledger_id -> Ok ledger_id
      | None -> Error ("workspace curator named a " ^ what ^ " this request does not show: " ^ value) in
    let* decision = match kind with
      | `Join_claim -> let+ id = shown "claim" claims in Ledger.Join_claim id
      | `Create_claim -> Ok (Ledger.Create_claim value)
      | `Join_new_claim -> let+ creator = shown "selected fact" facts in Ledger.Join_new_claim creator
      | `Join_conflict -> let+ id = shown "conflict" conflicts in Ledger.Join_conflict id
      | `Create_conflict -> Ok (Ledger.Create_conflict value)
      | `Join_new_conflict -> let+ creator = shown "selected fact" facts in Ledger.Join_new_conflict creator
      | `Exclude -> Ok (Ledger.Exclude value)
    in
    Ok ({ fact; decision } : Ledger.assignment) in
  let* assignments = Masc_result_list.map parse rows in
  Ledger.prepare ~selected:batch.selected assignments
  |> Result.map_error Ledger.apply_error_to_string
;;

let response ~batch =
  let count = List.length (Request.selected_ids batch) in
  let row = Shape.(closed (
    let+ id = need "fact_id" text
    and+ kind = need "kind" (one_of (actions batch))
    and+ value = need "value" text in
    id, kind, value))
  in
  Shape.closed (Shape.need "decisions" (Shape.many ~least:count ~most:count row))
  |> Shape.checked (resolve batch)
;;

let decode ~batch = Shape.read (response ~batch) "workspace curator decisions"
