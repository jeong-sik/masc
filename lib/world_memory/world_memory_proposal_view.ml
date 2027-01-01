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

type sources =
  | Classified of Ledger.t option
  | Resolved of View.view

let selected ~base_path ~reads_keeper ledger proposals =
  let module Context = Workspace_memory_context in
  (* The entire classification has already passed the reader projection.
     Selecting proposers before that cut could reveal a partially private
     claim. A World source without a visible disposition needs no store. *)
  let lookup, sources =
    Sources.index ledger ~fact:fst ~disposition:snd (Ledger.dispositions ledger)
  in
  let requested =
    List.concat_map (fun ({ keeper_id; source_fact_ids; _ } : proposal) ->
      List.filter_map (fun id ->
        Option.map (fun _ -> keeper_id, id) (lookup ~keeper_id id)) source_fact_ids)
      proposals
  in
  let current = Context.observe_statements ~base_path ~reads_keeper ~sources:requested in
  let find ~keeper_id memory_id =
    Option.map (fun (fact, disposition) ->
      let current_claim, source_state =
        match current ~keeper_id ~memory_id with
        | Context.Available claim -> Some claim, View.Source_present
        | Missing -> None, View.Source_absent
        | Unavailable _ -> None, View.Source_unavailable
      in
      { View.fact; disposition; current_claim; source_state })
      (lookup ~keeper_id memory_id)
  in
  ledger, find, sources
;;

let compare_sources ~base_path ~reads_keeper view (fact : world_fact) =
  let proposals = proposals_of_provenance fact.provenance in
  let ledger, find, sources =
    match view with
    | Classified None | Resolved View.Ledger_missing ->
      Ledger.empty, (fun ~keeper_id:_ _ -> None), Sources.of_ledger Ledger.empty
    | Classified (Some ledger) -> selected ~base_path ~reads_keeper ledger proposals
    | Resolved (View.Ledger_available { ledger; facts; _ }) ->
      let find, sources =
        Sources.index ledger ~fact:(fun (row : View.fact_row) -> row.fact)
          ~disposition:(fun row -> row.disposition) facts
      in
      ledger, find, sources
  in
  let proposer ({ keeper_id; source_fact_ids; _ } : proposal) =
    let members = List.filter_map (find ~keeper_id) source_fact_ids in
    let complete = members <> [] && List.compare_lengths members source_fact_ids = 0 in
    { keeper_id; complete; members }
  in
  let common_claim =
    Option.bind (Sources.proposed_claim ~shared_claim:(Sources.shared_claim sources) fact)
      (fun claim -> Ledger.claim_text ledger claim.claim_id)
  in
  { fact_id = fact.fact_id; revision = fact.revision; common_claim
  ; proposers = List.map proposer proposals }
;;

let read ~reads_keeper ~base_path ~fact_id ~revision view =
  let open Result.Syntax in
  let+ snapshot = World_memory_view.read ~reads_keeper ~base_path in
  match snapshot with
  | World_memory_view.Missing -> None
  | Available { facts; _ } ->
    List.find_opt (fun (fact : world_fact) ->
      String.equal fact_id fact.fact_id && revision = fact.revision) facts
    |> Option.map (compare_sources ~base_path ~reads_keeper view)
;;
