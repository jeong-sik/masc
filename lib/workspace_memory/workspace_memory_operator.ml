module Ledger = Workspace_memory_ledger
module Owners = Map.Make (String)

open Result.Syntax

let reader () =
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
;;

type t = bool Owners.t

let allowed scope keeper = Owners.find_opt keeper scope = Some true
let ledger scope raw = Ledger.for_reader ~reads_keeper:(allowed scope) raw

let capture (raw : Ledger.reconciliation) =
  let* reads = reader () in
  let add scope fact =
    let keeper = Ledger.fact_keeper_id fact in
    if Owners.mem keeper scope then scope else Owners.add keeper (reads keeper) scope
  in
  (* Dispositions also cover contributors absent from the current snapshot,
     for example when a store is temporarily unreadable. *)
  let scope = List.fold_left (fun acc (fact, _) -> add acc fact) Owners.empty
      (Ledger.dispositions raw.ledger) in
  let scope = List.fold_left (fun acc (f : Ledger.pending_fact) -> add acc f.fact) scope raw.current_facts in
  let shown = ledger scope raw.ledger in
  let readable fact = allowed scope (Ledger.fact_keeper_id fact) in
  let candidate (f : Ledger.pending_fact) =
    readable f.fact &&
    (Option.is_none (Ledger.disposition raw.ledger f.fact)
     || Option.is_some (Ledger.disposition shown f.fact))
  in
  let previous_claims =
    Ledger.Fact_map.filter_map (fun fact ids ->
      if not (readable fact) then None
      else Some (List.filter (fun id -> Option.is_some (Ledger.claim_text shown id)) ids))
      raw.previous_claims
  in
  Ok (scope, { Ledger.ledger = shown
             ; new_facts = List.filter candidate raw.new_facts
             ; current_facts = List.filter candidate raw.current_facts
             ; previous_claims
             ; vanished = [] })
;;

let confirm scope =
  let* reads = reader () in
  if Owners.for_all (fun keeper prior -> Bool.equal (reads keeper) prior) scope then Ok ()
  else Error "workspace memory reader permissions changed"
;;
