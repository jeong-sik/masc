type conflict =
  { from_fact_id : string
  ; to_fact_id : string
  ; reason : string
  ; members : World_memory_types.world_fact list
  }

type available =
  { facts : World_memory_types.world_fact list
  ; edges : World_memory_types.world_edge list
  ; conflicts : conflict list
  ; digest : World_memory_types.world_digest option
  ; index_count : int
  ; last_committed_seq : (int, World_memory_store.store_error) result
  }

type t =
  | Missing
  | Available of available

let supporting_keepers (fact : World_memory_types.world_fact) =
  World_memory_types.keepers_of_provenance fact.provenance
;;

let support_count (fact : World_memory_types.world_fact) =
  List.length (World_memory_types.proposals_of_provenance fact.provenance)
;;

let shared_facts (snapshot : World_memory_store.consistent_snapshot) =
  List.filter
    (fun (f : World_memory_types.world_fact) ->
       not (World_memory_types.is_private_scope f.scope)
       && World_memory_types.is_active_lifecycle f.lifecycle)
    snapshot.facts
;;

let index_facts facts =
  let fact_tbl : (string, World_memory_types.world_fact) Hashtbl.t =
    Hashtbl.create (max 16 (List.length facts))
  in
  List.iter
    (fun (f : World_memory_types.world_fact) -> Hashtbl.replace fact_tbl f.fact_id f)
    facts;
  fact_tbl
;;

(* The store can omit inactive facts while still returning every edge. *)
let shared_edge fact_tbl (e : World_memory_types.world_edge) =
  Hashtbl.mem fact_tbl e.from_fact_id && Hashtbl.mem fact_tbl e.to_fact_id
;;

let contradicts (e : World_memory_types.world_edge) =
  match e.kind with
  | World_memory_types.Contradicts -> true
  | Supersedes | Refines -> false
;;

let fold_shared_conflicts snapshot ~init ~f =
  let facts = shared_facts snapshot in
  (* A turn only needs a count, while the index needs both IDs. Neither
     needs a fact index until the first contradiction. *)
  let fact_tbl = lazy (index_facts facts) in
  let conflicts =
    List.fold_left
      (fun acc edge ->
         if contradicts edge && shared_edge (Lazy.force fact_tbl) edge then f acc edge else acc)
      init snapshot.edges
  in
  facts, conflicts
;;

let shared_facts_and_conflict_count snapshot =
  fold_shared_conflicts snapshot ~init:0 ~f:(fun count _ -> count + 1)
;;

let shared_facts_and_conflict_endpoints snapshot =
  let facts, reversed =
    fold_shared_conflicts snapshot ~init:[]
      ~f:(fun pairs (edge : World_memory_types.world_edge) ->
        (edge.from_fact_id, edge.to_fact_id) :: pairs)
  in
  facts, List.rev reversed
;;

let of_snapshot (snapshot : World_memory_store.consistent_snapshot) last_committed_seq =
  let facts = shared_facts snapshot in
  let fact_tbl = index_facts facts in
  let edges = List.filter (shared_edge fact_tbl) snapshot.edges in
  let conflicts =
    List.filter_map
      (fun (e : World_memory_types.world_edge) ->
         if contradicts e then
           Some
             { from_fact_id = e.from_fact_id
             ; to_fact_id = e.to_fact_id
             ; reason = e.reason
             ; members =
                 List.filter_map
                   (Hashtbl.find_opt fact_tbl)
                   [ e.from_fact_id; e.to_fact_id ]
             }
         else None)
      edges
  in
  { facts
  ; edges
  ; conflicts
  ; digest = snapshot.digest
  ; index_count = List.length snapshot.entries
  ; last_committed_seq
  }
;;

let read_available = World_memory_store.snapshot_reader ~project:of_snapshot

let read ~base_path =
  read_available ~base_path
  |> Result.map (function None -> Missing | Some view -> Available view)
;;
