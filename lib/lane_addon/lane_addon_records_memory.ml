module Memory = World_memory_types
module Store = World_memory_store
module Events = Map.Make (Int)

type t = {
  id : string;
  recorded_at : float;
  title : string;
  body : string;
}

let project (snapshot : Store.balance_snapshot) =
  let witness by_seq ((event : Memory.change_event), change) =
    (* Some views can infer an old event from the current row alone.
       Study requires a recorded version and the event's sharing check. *)
    match event.evidence with
    | None | Some (Memory.Edge_written _) -> by_seq
    | Some (Memory.Fact_written _) ->
      match change with
      | Store.Claim_added current | Claim_updated { previous = Some _; current } ->
        Events.add event.seq (event.target_id, event.recorded_at, current) by_seq
      | Claim_updated { previous = None; _ } | Claim_retracted _
      | Shared_edge _ | Shared_index | Shared_digest | Private_change | Missing_change_evidence -> by_seq in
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

(* A scheduled installation serves the operator across sessions. Use the
   operator's common read scope, even if one admin owns a private Keeper.
   Decide the entire page against one authorization state. If that state
   is unavailable the caller must retry without advancing the cursor. *)
let operator_reader () =
  let caller = Keeper_access.Operator_keeper_turn in
  let scope = Keeper_access_scope.Private_read in
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access -> Error "Keeper access is unavailable"
  | Test_operator_access -> Ok (fun keeper -> Keeper_access.check_in_process ~caller ~scope ~keeper)
  | Multi_account_zone zone ->
    match Authz_zone.read zone with
    | Error reason -> Error (Keeper_access.refusal_to_string (Keeper_access.Unjudged reason))
    | Ok trusted ->
      let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
      Ok (fun keeper -> Keeper_access.check ~state ~caller ~scope ~keeper)

(* The facts and their change evidence come from one SQLite read transaction. *)
let read ~base_path =
  let open Result.Syntax in
  let* reads_keeper = operator_reader () in
  let reads_fact = Memory.fact_readable ~reads_keeper in
  match Store.read_balance_snapshot ~reads_keeper ~reads_fact ~base_path with
  | Ok snapshot -> Ok (project snapshot)
  | Error (Store.Db_unavailable _) -> Error "World Memory database is unavailable"
  | Error (Invalid_state _) -> Error "World Memory inventory or change log is invalid"
