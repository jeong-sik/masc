open Result.Syntax
open World_memory_types
module Ids = Set_util.StringSet
module By_id = Set_util.StringMap

type t =
  { fact_id : string
  ; scope : scope
  ; claim : string
  ; from : string list
  ; replaceable : bool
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

let select ~keeper_id ~held facts =
  List.filter (fun (fact : world_fact) -> is_active_lifecycle fact.lifecycle) facts
  |> List.sort (fun (a : world_fact) (b : world_fact) ->
    match Int.compare a.created_seq b.created_seq with
    | 0 -> String.compare a.fact_id b.fact_id
    | order -> order)
  |> List.filter_map (fun (fact : world_fact) ->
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
        ; replaceable = alone ~keeper_id fact
        })
;;

let read ~reads_keeper ~base_path ~keepers_dir ~keeper_id ~current =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* facts =
      World_memory_db.read ~base_path (World_memory_rows.facts ~include_inactive:false)
      |> Result.map_error World_memory_db.error_to_string
    in
    let reads_keeper = Workspace_memory_visibility.for_projection ~reads_keeper in
    let own =
      List.filter
        (fun fact ->
           (not (List.is_empty (sources ~keeper_id fact))) && fact_readable ~reads_keeper fact)
        (Option.value facts ~default:[])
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
      select ~keeper_id ~held own)
;;
