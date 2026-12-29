open World_memory_types
module Ledger = Workspace_memory_ledger
module Sources = World_memory_sources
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
    Sources.index ledger ~fact:(fun (row : View.fact_row) -> row.fact)
      ~disposition:(fun row -> row.disposition) rows
  in
  let proposer ({ keeper_id; source_fact_ids } : proposal) =
    let members = List.filter_map (find ~keeper_id) source_fact_ids in
    let complete = members <> [] && List.compare_lengths members source_fact_ids = 0 in
    { keeper_id; complete; members }
  in
  let common_claim =
    Option.bind (Sources.proposed_claim ~shared_claim:(Sources.shared_claim sources) fact)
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
