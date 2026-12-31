open Result.Syntax
open World_memory_types
module Ids = Set_util.StringSet
module By_id = Set_util.StringMap

type standing =
  | Replaceable
  | Not_replaceable
  | In_wiki_page of string

type t =
  { fact_id : string
  ; scope : scope
  ; claim : string
  ; from : string list
  ; standing : standing
  }

(* The original text fact and independent proposals following its fold are
   the only identities which can transfer to an identified claim. *)
let is_text_fact (fact : world_fact) =
  let matches = String.equal fact.fact_id in
  matches (fact_id_of_claim ~scope:fact.scope ~claim:fact.claim)
  || match fact.provenance with
     | Proposed_by proposal ->
       matches (fact_id_of_reproposal ~scope:fact.scope ~claim:fact.claim proposal)
     | Proposed_by_keepers _ -> false
;;

let alone ~keeper_id (fact : world_fact) =
  match fact.provenance, fact.lifecycle with
  | Proposed_by proposal, Working ->
    String.equal proposal.keeper_id keeper_id && is_text_fact fact
  | Proposed_by _, (Consolidated | Canonical | Superseded | Molted) | Proposed_by_keepers _, _ ->
    false
;;

let sources ~keeper_id (fact : world_fact) =
  List.concat_map
    (fun (proposal : proposal) ->
       if String.equal proposal.keeper_id keeper_id then proposal.source_fact_ids else [])
    (proposals_of_provenance fact.provenance)
;;

let standing ~keeper_id ~settled_in (fact : world_fact) =
  if is_active_lifecycle fact.lifecycle
  then Some (if alone ~keeper_id fact then Replaceable else Not_replaceable)
  else settled_in fact.fact_id |> Option.map (fun page -> In_wiki_page page)
;;

let select ~keeper_id ~held ~settled_in facts =
  List.filter_map
    (fun fact ->
       standing ~keeper_id ~settled_in fact |> Option.map (fun standing -> fact, standing))
    facts
  |> List.sort (fun ((a : world_fact), _) ((b : world_fact), _) ->
    match Int.compare a.created_seq b.created_seq with
    | 0 -> String.compare a.fact_id b.fact_id
    | order -> order)
  |> List.filter_map (fun ((fact : world_fact), standing) ->
    match
      sources ~keeper_id fact |> List.filter_map held |> List.sort_uniq String.compare
    with
    | [] -> None
    | from ->
      Some
        { fact_id = fact.fact_id
        ; scope = fact.scope
        ; claim = fact.claim
        ; from
        ; standing
        })
;;

let read ~reads_keeper ~base_path ~keepers_dir ~keeper_id ~current =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* stored =
      World_memory_db.read ~base_path (fun db ->
        let* active = World_memory_rows.facts ~include_inactive:false db in
        let+ settled = World_memory_settlement.settled_on db in
        active, settled)
      |> Result.map_error World_memory_db.error_to_string
    in
    let active, settled = Option.value stored ~default:([], []) in
    let pages =
      List.fold_left
        (fun pages ((fact : world_fact), page) -> By_id.add fact.fact_id page pages)
        By_id.empty settled
    in
    let reads_keeper = Workspace_memory_visibility.for_projection ~reads_keeper in
    let own =
      List.filter
        (fun fact ->
           (not (List.is_empty (sources ~keeper_id fact))) && fact_readable ~reads_keeper fact)
        (active @ List.map fst settled)
    in
    match own with
    | [] -> Ok []
    | _ :: _ ->
      let+ left = Keeper_memory_left.read ~keepers_dir ~keeper_id ~current in
      let current_ids =
        List.fold_left
          (fun ids fact -> Ids.add (Keeper_memory_os_types.memory_id fact) ids)
          Ids.empty current
      in
      let now =
        List.fold_left
          (fun now (row : Keeper_memory_left.absorbed) ->
             if row.into_current
             then By_id.add (Keeper_memory_os_types.memory_id row.left.fact) row.into now
             else now)
          By_id.empty left.absorbed
      in
      let held id = if Ids.mem id current_ids then Some id else By_id.find_opt id now in
      select ~keeper_id ~held ~settled_in:(fun fact_id -> By_id.find_opt fact_id pages) own)
;;
