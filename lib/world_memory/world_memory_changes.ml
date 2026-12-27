open Result.Syntax
open World_memory_types
module Ids = Set_util.StringSet
module By_id = Set_util.StringMap

(* What one reader gets of a state: the shared facts, the inactive ones too, and
   the ids of the index entries. *)
type readable =
  { facts : world_fact By_id.t
  ; entries : Ids.t
  }

let readable ~reads_keeper (snapshot : World_memory_snapshot.t) =
  let reads (fact : world_fact) =
    (not (is_private_scope fact.scope)) && fact_readable ~reads_keeper fact
  in
  let facts =
    List.fold_left
      (fun facts (fact : world_fact) ->
         if reads fact then By_id.add fact.fact_id fact facts else facts)
      By_id.empty snapshot.facts
  in
  let reads_entry =
    index_entry_readable ~reads_keeper
      ~facts:(World_memory_snapshot.shared_facts ~reads_keeper snapshot.facts)
  in
  let entries =
    List.fold_left
      (fun ids (entry : index_entry) ->
         if reads_entry entry then Ids.add entry.entry_id ids else ids)
      Ids.empty snapshot.entries
  in
  { facts; entries }
;;

(* A reconciliation of the whole index names no entry, so nobody gets it. *)
let gets { facts; entries } (event : change_event) =
  match event.kind, event.evidence with
  | Digest_committed, _ -> false
  | Index_upserted, _ -> Ids.mem event.target_id entries
  | (Fact_upserted | Fact_lifecycle_changed), _ -> By_id.mem event.target_id facts
  | Edge_added, Some (Edge_written { from_fact_id; to_fact_id; from_scope = _; to_scope = _ }) ->
    List.for_all (fun id -> By_id.mem id facts) [ event.target_id; from_fact_id; to_fact_id ]
  | Edge_added, (Some (Fact_written _) | None) -> false
;;

let read_log ~reads_keeper ~base_path ~since_seq ~limit =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let+ log =
      World_memory_db.read ~base_path (fun db ->
        let* snapshot = World_memory_snapshot.on_db ~include_inactive:true db in
        let+ events = World_memory_change_log.read db in
        let got = List.filter (gets (readable ~reads_keeper snapshot)) events in
        let page =
          List.filter (fun (event : change_event) -> event.seq > since_seq) got
          |> List.take limit
        in
        page, World_memory_change_log.head got)
    in
    Option.value log ~default:([], 0))
;;

type history =
  World_memory_snapshot.t * (change_event list, World_memory_db.error) result

let history_reader () =
  let read =
    World_memory_db.cached_reader
      ~load:(fun db ->
        let+ snapshot = World_memory_snapshot.on_db ~include_inactive:true db in
        snapshot, World_memory_change_log.read db)
      ~cacheable:(fun (_, log) -> Result.is_ok log)
  in
  fun ~base_path ->
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () -> read ~base_path)
;;

type public_replacement =
  { predecessor_fact_id : string
  ; predecessor_claim : string
  ; successor_fact_id : string
  ; successor_claim : string
  }

type shared_change =
  | Claim_added of fact_version
  | Claim_updated of { previous : fact_version option; current : fact_version }
  | Claim_retracted of { previous : fact_version option; current : fact_version }
  | Shared_edge of public_replacement option
  | Shared_index
  | Shared_digest
  | Private_change
  | Missing_change_evidence

module By_seq = Map.Make (Int)

(* The replacement that the edge written at [seq] told, when the edge and both
   facts still say so. *)
let public_replacement ~edges ~seq ~(successor : world_fact) ~(predecessor : world_fact) =
  match By_seq.find_opt seq edges with
  | Some (edge : world_edge)
    when edge.kind = Supersedes
         && String.equal edge.from_fact_id successor.fact_id
         && String.equal edge.to_fact_id predecessor.fact_id
         && not (String.equal edge.from_fact_id edge.to_fact_id)
         && predecessor.lifecycle = Superseded
         && predecessor.updated_seq < seq
         && successor.created_seq < seq
         && (is_active_lifecycle successor.lifecycle || successor.lifecycle = Superseded) ->
    Some
      { predecessor_fact_id = predecessor.fact_id
      ; predecessor_claim = predecessor.claim
      ; successor_fact_id = successor.fact_id
      ; successor_claim = successor.claim
      }
  | Some _ | None -> None
;;

let is_private_version (version : fact_version) = is_private_scope version.version_scope

let change_of_fact ~kind ~previous ~current =
  if is_private_version current || Option.exists is_private_version previous
  then Private_change
  else if kind = Fact_upserted && Option.is_none previous
  then Claim_added current
  else if is_active_lifecycle current.version_lifecycle
  then Claim_updated { previous; current }
  else Claim_retracted { previous; current }
;;

let change_for_reader ~reads_keeper (snapshot : World_memory_snapshot.t) =
  let readable = readable ~reads_keeper snapshot in
  let edges =
    List.fold_left
      (fun edges (edge : world_edge) -> By_seq.add edge.created_seq edge edges)
      By_seq.empty snapshot.edges
  in
  let change_of_edge ~seq ~from_fact_id ~to_fact_id =
    match By_id.find_opt from_fact_id readable.facts, By_id.find_opt to_fact_id readable.facts with
    | Some successor, Some predecessor ->
      Shared_edge (public_replacement ~edges ~seq ~successor ~predecessor)
    | None, _ | _, None -> Private_change
  in
  fun (event : change_event) ->
    match event.kind, event.evidence with
    | _ when not (gets readable event) -> Private_change
    | Index_upserted, None -> Shared_index
    | Digest_committed, None -> Shared_digest
    | ((Fact_upserted | Fact_lifecycle_changed) as kind), Some (Fact_written { previous; current }) ->
      change_of_fact ~kind ~previous ~current
    | Edge_added, Some (Edge_written { from_fact_id; from_scope; to_fact_id; to_scope })
      when String.equal from_fact_id event.target_id ->
      if is_private_scope from_scope || is_private_scope to_scope
      then Private_change
      else change_of_edge ~seq:event.seq ~from_fact_id ~to_fact_id
    | (Fact_upserted | Fact_lifecycle_changed), (None | Some (Edge_written _))
    | Edge_added, (None | Some (Fact_written _ | Edge_written _))
    | (Index_upserted | Digest_committed), Some _ -> Missing_change_evidence
;;

type balance_snapshot =
  { inventory : World_memory_snapshot.t
  ; changes : (change_event * shared_change) list
  ; retained_from_seq : int option
  ; observed_rev : int
  ; head : int
  ; verified : bool
  }

let nothing =
  { inventory = World_memory_snapshot.empty
  ; changes = []
  ; retained_from_seq = None
  ; observed_rev = 0
  ; head = 0
  ; verified = false
  }
;;

let balance_on ~reads_keeper db =
  let module Check = World_memory_history_check in
  let* inventory = World_memory_snapshot.on_db ~include_inactive:true db in
  let* events = World_memory_change_log.read db in
  let+ report = Check.on_db db ~facts:inventory.facts ~events in
  let change_of = change_for_reader ~reads_keeper inventory in
  let changes =
    List.map
      (fun event ->
         match change_of event with
         | (Claim_added _ | Claim_updated _ | Claim_retracted _) when Check.disputed report event ->
           event, Missing_change_evidence
         | (Claim_added _ | Claim_updated _ | Claim_retracted _ | Shared_edge _ | Shared_index
           | Shared_digest | Private_change | Missing_change_evidence) as change -> event, change)
      events
  in
  let told =
    List.filter_map
      (fun ((event : change_event), change) ->
         match change with
         | Private_change -> None
         | Claim_added _ | Claim_updated _ | Claim_retracted _ | Shared_edge _ | Shared_index
         | Shared_digest | Missing_change_evidence -> Some event)
      changes
  in
  { inventory
  ; changes
  ; retained_from_seq =
      (match told with
       | [] -> None
       | first :: _ -> Some first.seq)
  ; observed_rev = World_memory_change_log.head told
  ; head = World_memory_change_log.head events
  ; verified = Check.complete report
  }
;;

let read_balance_snapshot ~reads_keeper ~base_path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    World_memory_db.read ~base_path (balance_on ~reads_keeper)
    |> Result.map (Option.value ~default:nothing))
;;
