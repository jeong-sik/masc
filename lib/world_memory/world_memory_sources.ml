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

type t =
  { claims : shared_claim list
  ; shared_claim : shared_claims
  ; lookup : keeper_id:string -> string -> Ledger.disposition option
  }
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
  let lookup ~keeper_id source =
    Option.bind (find ~keeper_id source) (fun row ->
      match disposition row with
      | Ledger.Claim_member id when not (Hashtbl.mem claims id) -> None
      | (Ledger.Claim_member _ | Ledger.Conflict_member _ | Ledger.Excluded _) as member ->
        Some member)
  in
  let shared_claim ~keeper_id ~source_fact_ids =
    let resolve source =
      match lookup ~keeper_id source with
      | Some (Ledger.Claim_member id) -> Hashtbl.find_opt claims id
      | Some (Ledger.Conflict_member _ | Ledger.Excluded _) | None -> None
    in
    common_claim ~resolve source_fact_ids
  in
  let claims = Hashtbl.fold (fun _ claim acc -> claim :: acc) claims [] in
  find, { claims; shared_claim; lookup }
;;

let of_ledger ledger =
  snd (index ledger ~fact:fst ~disposition:snd (Ledger.dispositions ledger))
;;

type alignment = One_claim | Multiple_claims | In_conflict | Unresolved
[@@deriving enumerate]

let alignment_to_string = function
  | One_claim -> "one_claim"
  | Multiple_claims -> "multiple_claims"
  | In_conflict -> "in_conflict"
  | Unresolved -> "unresolved"
;;

let alignment t (fact : world_fact) =
  if is_private_scope fact.scope then Unresolved
  else
    match proposed_claim ~shared_claim:t.shared_claim fact with
    | Some _ -> One_claim
    | None ->
      let sources (p : proposal) =
        match p.source_fact_ids with
        | [] -> [ None ]
        | ids -> List.map (t.lookup ~keeper_id:p.keeper_id) ids
      in
      let rows = List.concat_map sources (proposals_of_provenance fact.provenance) in
      let conflict = function
        | Some (Ledger.Conflict_member _) -> true
        | Some (Ledger.Claim_member _ | Ledger.Excluded _) | None -> false
      in
      let classified = function
        | Some (Ledger.Claim_member _) -> true
        | Some (Ledger.Conflict_member _ | Ledger.Excluded _) | None -> false
      in
      if List.exists conflict rows then In_conflict
      else if rows <> [] && List.for_all classified rows then Multiple_claims
      else Unresolved
;;

let originals facts =
  List.concat_map (fun (fact : world_fact) -> proposals_of_provenance fact.provenance) facts
  |> List.concat_map (fun (p : proposal) ->
       List.map (fun id -> p.keeper_id, id) p.source_fact_ids)
;;

let has_ordinary sources =
  List.exists (fun (_, id) -> Keeper_memory_os_types.is_ordinary_memory_id id) sources
;;

let observe ~base_path ~reads_keeper ~sources =
  if has_ordinary sources then
    match Ledger.read_curator_for_reader ~base_path ~reads_keeper with
    | Ok ledger -> alignment (of_ledger ledger)
    | Error _ -> Fun.const Unresolved
  else Fun.const Unresolved
;;

module Facts = Set_util.StringMap

type observation =
  { receipt : Ledger.curator_receipt
  ; values : (scope * provenance * alignment) Facts.t
  }

let observed observation (fact : world_fact) =
  match Facts.find_opt fact.fact_id observation.values with
  | Some (scope, proposals, value) when scope = fact.scope && proposals = fact.provenance ->
    Some value
  | Some _ | None -> None
;;

let observed_alignment observation fact =
  Option.bind observation (fun prior -> observed prior fact) |> Option.value ~default:Unresolved
;;

let reobserve ~previous ~base_path ~reads_keeper facts =
  if not (has_ordinary (originals facts)) then None
  else
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let reusable = Option.bind previous (fun prior ->
        if List.for_all (fun fact -> Option.is_some (observed prior fact)) facts
        then Some prior.receipt else None) in
      match Ledger.refresh_curator_for_reader ~previous:reusable ~base_path ~reads_keeper with
      | Error _ -> None
      | Ok None -> previous
      | Ok (Some (receipt, ledger)) ->
        (* Drop the index and the full ledger before waiting for a model. *)
        let classify = alignment (of_ledger ledger) in
        let remember values (fact : world_fact) =
          Facts.add fact.fact_id (fact.scope, fact.provenance, classify fact) values in
        Some { receipt; values = List.fold_left remember Facts.empty facts })
;;
