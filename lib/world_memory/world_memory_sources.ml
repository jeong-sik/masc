open World_memory_types
module Ledger = Workspace_memory_ledger

type shared_claims = keeper_id:string -> source_fact_ids:string list -> shared_claim option

let common_claim ~resolve = function
  | [] -> None
  | first :: rest ->
    Option.bind (resolve first) (fun (claim : shared_claim) ->
      let same (other : shared_claim) = String.equal claim.claim_id other.claim_id in
      if List.for_all (fun source -> Option.exists same (resolve source)) rest
      then Some claim
      else None)
;;

let proposed_claim ~(shared_claim : shared_claims) (fact : world_fact) =
  let resolve (p : proposal) =
    shared_claim ~keeper_id:p.keeper_id ~source_fact_ids:p.source_fact_ids
  in
  if is_private_scope fact.scope then None
  else common_claim ~resolve (proposals_of_provenance fact.provenance)
;;

type t = { claims : shared_claim list; shared_claim : shared_claims }
let claims t = t.claims
let shared_claim t = t.shared_claim

let index ledger ~fact ~disposition rows =
  let claims = Hashtbl.create 1024 in
  List.iter
    (fun (provenance : Ledger.claim_provenance) ->
       let corroborated =
         match provenance.stage with
         | Ledger.Observed -> false
         | Ledger.Consolidated | Ledger.Crystallized -> true
       in
       Hashtbl.replace claims provenance.claim_id { claim_id = provenance.claim_id; corroborated })
    (Ledger.all_claim_provenance ledger);
  let by_source = Hashtbl.create 1024 in
  List.iter (fun row ->
    match fact row with
    | Ledger.Ordinary { keeper_id; claim_sha256 } ->
      let id = Keeper_memory_os_types.ordinary_memory_id_of_digest claim_sha256 in
      Hashtbl.replace by_source (keeper_id, id) row
    | Ledger.Source_bound _ -> ()) rows;
  let find ~keeper_id source = Hashtbl.find_opt by_source (keeper_id, source) in
  let shared_claim ~keeper_id ~source_fact_ids =
    let resolve source =
      match Option.map disposition (find ~keeper_id source) with
      | Some (Ledger.Claim_member id) -> Hashtbl.find_opt claims id
      | Some (Ledger.Conflict_member _ | Ledger.Excluded _) | None -> None
    in
    common_claim ~resolve source_fact_ids
  in
  let claims = Hashtbl.fold (fun _ claim acc -> claim :: acc) claims [] in
  find, { claims; shared_claim }
;;

let of_ledger ledger =
  snd (index ledger ~fact:fst ~disposition:snd (Ledger.dispositions ledger))
;;

module View = Workspace_memory_ledger_view

type proposer =
  { keeper_id : string
  ; complete : bool
  ; members : View.fact_row list
  }

type comparison =
  { fact_id : string
  ; revision : int
  ; common_claim : string option
  ; proposers : proposer list
  }

let compare_sources view (fact : world_fact) =
  let ledger, rows = match view with
    | View.Ledger_missing -> Ledger.empty, []
    | View.Ledger_available { ledger; facts; _ } -> ledger, facts
  in
  let find, sources =
    index ledger ~fact:(fun (row : View.fact_row) -> row.fact)
      ~disposition:(fun row -> row.disposition) rows
  in
  let proposer ({ keeper_id; source_fact_ids } : proposal) =
    let members = List.filter_map (find ~keeper_id) source_fact_ids in
    let complete = members <> [] && List.compare_lengths members source_fact_ids = 0 in
    { keeper_id; complete; members }
  in
  let common_claim =
    Option.bind (proposed_claim ~shared_claim:sources.shared_claim fact)
      (fun claim -> Ledger.claim_text ledger claim.claim_id)
  in
  { fact_id = fact.fact_id; revision = fact.revision; common_claim
  ; proposers = List.map proposer (proposals_of_provenance fact.provenance) }
;;

let read ~reads_keeper ~base_path ~fact_id ~revision view =
  let open Result.Syntax in
  let+ snapshot = World_memory_view.read ~reads_keeper ~base_path in
  match snapshot with
  | World_memory_view.Missing -> None
  | Available { facts; _ } ->
    List.find_opt (fun (fact : world_fact) ->
      String.equal fact_id fact.fact_id && revision = fact.revision) facts
    |> Option.map (compare_sources view)
;;
