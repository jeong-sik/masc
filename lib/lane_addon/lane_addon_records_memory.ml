open Result.Syntax
module Memory = World_memory_types
module Store = World_memory_store
module Events = Map.Make (Int)

type t = {
  id : string;
  recorded_at : float;
  title : string;
  body : string;
}

let project (snapshot : Store.consistent_snapshot) changes =
  let* events, _ = changes in
  let classify = Store.shared_change_of_snapshot snapshot in
  let witness by_seq (event : Memory.change_event) =
    (* Some views can infer an old event from the current row alone.
       Study requires a recorded version and the event's sharing check. *)
    match event.evidence with
    | None | Some (Memory.Edge_written _) -> by_seq
    | Some (Memory.Fact_written _) ->
      match classify event with
      | Store.Claim_added current | Claim_updated { previous = Some _; current } ->
        Events.add event.seq (event.target_id, event.recorded_at, current) by_seq
      | Claim_updated { previous = None; _ } | Claim_retracted _
      | Shared_edge _ | Shared_index | Shared_digest | Private_change | Missing_change_evidence -> by_seq in
  let by_seq = List.fold_left witness Events.empty events in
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
  Ok (List.filter_map current snapshot.facts)

(* Cache the shareable projection only. The facts and their change
   evidence come from a single SQLite read transaction. *)
let history = Store.history_reader ~page:Tail ~limit:Store.max_change_log_rows ~project

let read ~base_path =
  match history ~base_path with
  | Ok None -> Ok []
  | Ok (Some (Ok claims)) -> Ok claims
  | Error error | Ok (Some (Error error)) ->
    match error with
    | Store.Db_unavailable _ -> Error "World Memory database is unavailable"
    | Invalid_state _ -> Error "World Memory inventory or change log is invalid"
