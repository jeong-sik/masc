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

let readable ({ current; retired } : World_memory_snapshot.readable_history) =
  let add facts (fact : world_fact) = By_id.add fact.fact_id fact facts in
  let active = List.fold_left add By_id.empty current.visible_facts in
  let facts = List.fold_left add active retired in
  let entries =
    List.fold_left
      (fun ids (entry : index_entry) -> Ids.add entry.entry_id ids)
      Ids.empty current.visible_entries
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
        let shown = World_memory_snapshot.for_history ~reads_keeper snapshot in
        let got = List.filter (gets (readable shown)) events in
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

type relation =
  { edge : world_edge
  ; from_claim : string
  ; to_claim : string
  ; replaces_retired : bool
  }

type public_replacement =
  { predecessor_fact_id : string
  ; predecessor_claim : string
  ; successor_claim : string
  }

let replacement relation =
  if relation.replaces_retired then
    Some
      { predecessor_fact_id = relation.edge.to_fact_id
      ; predecessor_claim = relation.to_claim
      ; successor_claim = relation.from_claim
      }
  else None
;;

type shared_change =
  | Claim_added of fact_version
  | Claim_updated of { previous : fact_version option; current : fact_version }
  | Claim_retracted of { previous : fact_version option; current : fact_version }
  | Shared_edge of relation option
  | Shared_index
  | Private_change
  | Missing_change_evidence

let advances_reader = function
  | Private_change -> false
  | Claim_added _ | Claim_updated _ | Claim_retracted _ | Shared_edge _ | Shared_index
  | Missing_change_evidence -> true
;;

module By_seq = Map.Make (Int)

(* A later edit may change the live map. It cannot rewrite the endpoints
   of an earlier relation. Check both versions against the scopes recorded
   by the edge and retain the live map's visibility for ordinary relations. *)
let dated_relation ~history ~edges ~seq ~from_scope ~to_scope
      (source : world_fact) (target : world_fact) =
  let open Option.Syntax in
  let* report = history in
  let* (edge : world_edge) = By_seq.find_opt seq edges in
  let at_write = World_memory_history_check.version_before report ~before:seq in
  let* a = at_write source in
  let* b = at_write target in
  let replaces_retired =
    edge.kind = Supersedes && b.version_lifecycle = Superseded
    && target.lifecycle = Superseded && target.updated_seq < seq
    && (is_active_lifecycle source.lifecycle || source.lifecycle = Superseded)
  in
  let active_pair =
    is_active_lifecycle source.lifecycle && is_active_lifecycle target.lifecycle
    && is_active_lifecycle b.version_lifecycle
  in
  if String.equal edge.from_fact_id source.fact_id && String.equal edge.to_fact_id target.fact_id
     && Result.is_ok (check_edge_endpoints ~from_fact_id:edge.from_fact_id ~to_fact_id:edge.to_fact_id)
     && a.version_scope = from_scope && b.version_scope = to_scope
     && is_active_lifecycle a.version_lifecycle && (replaces_retired || active_pair)
  then Some { edge; from_claim = a.version_text; to_claim = b.version_text; replaces_retired }
  else None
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

let change_for_reader ~history ~edges shown =
  let readable = readable shown in
  let edges =
    match history with
    | None -> By_seq.empty
    | Some _ ->
      List.fold_left
        (fun edges (edge : world_edge) -> By_seq.add edge.created_seq edge edges)
        By_seq.empty edges
  in
  let change_of_edge ~seq ~from_fact_id ~to_fact_id ~from_scope ~to_scope =
    match By_id.find_opt from_fact_id readable.facts, By_id.find_opt to_fact_id readable.facts with
    | Some source, Some target ->
      Shared_edge (dated_relation ~history ~edges ~seq ~from_scope ~to_scope source target)
    | None, _ | _, None -> Private_change
  in
  fun (event : change_event) ->
    match event.kind, event.evidence with
    | _ when not (gets readable event) -> Private_change
    | Index_upserted, None -> Shared_index
    | Digest_committed, _ -> Private_change
    | ((Fact_upserted | Fact_lifecycle_changed) as kind), Some (Fact_written { previous; current }) ->
      change_of_fact ~kind ~previous ~current
    | Edge_added, Some (Edge_written { from_fact_id; from_scope; to_fact_id; to_scope })
      when String.equal from_fact_id event.target_id ->
      if is_private_scope from_scope || is_private_scope to_scope
      then Private_change
      else change_of_edge ~seq:event.seq ~from_fact_id ~to_fact_id ~from_scope ~to_scope
    | (Fact_upserted | Fact_lifecycle_changed), (None | Some (Edge_written _))
    | Edge_added, (None | Some (Fact_written _ | Edge_written _))
    | Index_upserted, Some _ -> Missing_change_evidence
;;

let reader_head shown events =
  let change_of = change_for_reader ~history:None ~edges:[] shown in
  List.filter (fun event -> advances_reader (change_of event)) events
  |> World_memory_change_log.head
;;

type store_state = Missing | Available
[@@deriving enumerate]

type balance_snapshot =
  { store_state : store_state
  ; inventory : World_memory_snapshot.t
  ; active_facts : world_fact list
  ; changes : (change_event * shared_change) list
  ; retained_from_seq : int option
  ; observed_rev : int
  ; head : int
  ; verified : bool
  }

let nothing =
  { store_state = Missing
  ; inventory = World_memory_snapshot.empty
  ; active_facts = []
  ; changes = []
  ; retained_from_seq = None
  ; observed_rev = 0
  ; head = 0
  ; verified = false
  }
;;

let checked_history db =
  let* inventory = World_memory_snapshot.on_db ~include_inactive:true db in
  let* events = World_memory_change_log.read db in
  let+ report = World_memory_history_check.on_db db ~facts:inventory.facts ~events in
  inventory, events, report
;;

(* A question can refer to the same history over several provider calls.
   Only the database read is shared. Applying a reader's current rights
   to a different reader's already filtered answer would lose changes. *)
let read_checked =
  World_memory_db.cached_reader ~load:checked_history ~cacheable:(Fun.const true)
;;

let balance ~reads_keeper (inventory, events, report) =
  let module Check = World_memory_history_check in
  let shown = World_memory_snapshot.for_history ~reads_keeper inventory in
  let change_of = change_for_reader ~history:(Some report) ~edges:inventory.edges shown in
  let changes =
    List.map
      (fun event ->
         match change_of event with
         | (Claim_added _ | Claim_updated _ | Claim_retracted _) when Check.disputed report event ->
           event, Missing_change_evidence
         | (Claim_added _ | Claim_updated _ | Claim_retracted _ | Shared_edge _ | Shared_index
           | Private_change | Missing_change_evidence) as change -> event, change)
      events
  in
  let told =
    List.filter_map
      (fun ((event : change_event), change) -> if advances_reader change then Some event else None)
      changes
  in
  { store_state = Available
  ; inventory
  ; active_facts = shown.current.visible_facts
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
    let+ checked = read_checked ~base_path in
    Option.fold checked ~none:nothing ~some:(balance ~reads_keeper))
;;
