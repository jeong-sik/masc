module Ledger = Workspace_memory_ledger
module Owners = Map.Make (String)

open Result.Syntax

type t = bool Owners.t

let allowed scope keeper = Owners.find_opt keeper scope = Some true
let ledger scope raw = Ledger.for_reader ~reads_keeper:(allowed scope) raw

let capture (raw : Ledger.reconciliation) =
  let* reads = Keeper_access.operator_reader () in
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
    Ledger.Fact_map.filter_map (fun fact claims ->
      if not (readable fact) then None
      else Some (List.filter (fun (prior : Ledger.previous_claim) ->
        Option.is_some (Ledger.claim_text shown prior.previous_id)) claims))
      raw.previous_claims
  in
  Ok (scope, { Ledger.ledger = shown
             ; new_facts = List.filter candidate raw.new_facts
             ; current_facts = List.filter candidate raw.current_facts
             ; previous_claims
             ; vanished = [] })
;;

type readership = Unchanged | Changed

let confirm scope =
  let+ reads = Keeper_access.operator_reader () in
  if Owners.for_all (fun keeper prior -> Bool.equal (reads keeper) prior) scope
  then Unchanged else Changed
;;

(* A Keeper's last comparison source can disappear while the subject
   itself stays. The current check only covers owners that remain. *)
let keep_revalidated_search ~previous ~current = function
  | None -> Ok None
  | Some _ as search ->
    if Owners.equal Bool.equal previous current then Ok search
    else
      let+ readers = confirm previous in
      match readers with Unchanged -> search | Changed -> None
;;
