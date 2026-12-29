module Memory = World_memory_types
module Changes = World_memory_changes
module Events = Map.Make (Int)

type t = {
  id : string;
  recorded_at : float;
  title : string;
  body : string;
}

let project (snapshot : Changes.balance_snapshot) =
  let witness by_seq ((event : Memory.change_event), change) =
    (* Some views can infer an old event from the current row alone.
       Study requires a recorded version and the event's sharing check. *)
    match event.evidence with
    | None | Some (Memory.Edge_written _) -> by_seq
    | Some (Memory.Fact_written _) ->
      match change with
      | Changes.Claim_added current | Claim_updated { previous = Some _; current } ->
        Events.add event.seq (event.target_id, event.recorded_at, current) by_seq
      | Claim_updated { previous = None; _ } | Claim_retracted _
      | Shared_edge _ | Shared_index | Private_change | Missing_change_evidence -> by_seq in
  let by_seq = List.fold_left witness Events.empty snapshot.changes in
  let current (fact : Memory.world_fact) =
    match Events.find_opt fact.updated_seq by_seq with
    | Some (id, recorded_at, version)
      when String.equal fact.fact_id id && Memory.is_active_lifecycle fact.lifecycle
        && not (Memory.is_private_scope fact.scope) && Memory.fact_version fact = version ->
      let title = "World Memory · " ^ Keeper_memory_os_types.category_to_string fact.category in
      let body = Printf.sprintf "lifecycle: %s\nrevision: %d\n%s"
          (Memory.lifecycle_to_string fact.lifecycle) fact.revision fact.claim in
      Some { id; recorded_at; title; body }
    | Some _ | None -> None in
  List.filter_map current snapshot.inventory.facts

(* The facts and their change evidence come from one SQLite read transaction. *)
let read ~base_path =
  let open Result.Syntax in
  let* reads_keeper = Workspace_memory_operator.reader () in
  match Changes.read_balance_snapshot ~reads_keeper ~base_path with
  | Ok snapshot -> Ok (project snapshot)
  | Error (World_memory_db.Db_unavailable _) -> Error "World Memory database is unavailable"
  | Error (Invalid_state _) -> Error "World Memory inventory or change log is invalid"
