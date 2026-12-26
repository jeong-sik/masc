type conflict =
  { from_fact_id : string
  ; to_fact_id : string
  ; reason : string
  ; members : World_memory_types.world_fact list
  }

type change =
  { seq : int
  ; kind : World_memory_types.change_event_kind
  ; fact_id : string
  ; summary : string
  ; recorded_at : float
  }

type log =
  | Log_unavailable of World_memory_store.store_error
  | Log_available of
      { last_committed_seq : int
      ; committed_changes_count : int
      ; recent : change list
      }

type available =
  { facts : World_memory_types.world_fact list
  ; edges : World_memory_types.world_edge list
  ; conflicts : conflict list
  ; digest : World_memory_types.world_digest option
  ; index_count : int
  ; log : log
  }

type t =
  | Missing
  | Available of available

let recent_limit = 20

let supporting_keepers (fact : World_memory_types.world_fact) =
  World_memory_types.keepers_of_provenance fact.provenance
;;

let support_count (fact : World_memory_types.world_fact) =
  List.length (World_memory_types.proposals_of_provenance fact.provenance)
;;

let log_of_events ~reads_fact ~readable_entry_ids snapshot events =
  let classify = World_memory_store.shared_change_of_snapshot ~reads_fact snapshot in
  let visible_event (event : World_memory_types.change_event) =
    match classify event with
    | World_memory_store.Private_change
    | Missing_change_evidence
    | Shared_digest -> false
    | Shared_index ->
      World_memory_store.index_change_readable
        ~reads_entry_id:(Hashtbl.mem readable_entry_ids) event.target_id
    | Claim_added _ | Claim_updated _ | Claim_retracted _ | Shared_edge _ -> true
  in
  let visible = List.filter visible_event events in
  let last_committed_seq =
    List.fold_left
      (fun acc (ev : World_memory_types.change_event) -> max acc ev.seq)
      0
      visible
  in
  let recent =
    visible
    |> List.rev
    |> List.take recent_limit
    |> List.map (fun (ev : World_memory_types.change_event) ->
      { seq = ev.seq
      ; kind = ev.kind
      ; fact_id = ev.target_id
      ; summary = ev.summary
      ; recorded_at = ev.recorded_at
      })
  in
  Log_available
    { last_committed_seq
    ; committed_changes_count = List.length visible
    ; recent
    }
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

let fold_shared_conflicts ~reads_fact snapshot ~init ~f =
  let facts = List.filter reads_fact (shared_facts snapshot) in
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

let shared_facts_and_conflict_count ~reads_fact snapshot =
  fold_shared_conflicts ~reads_fact snapshot ~init:0 ~f:(fun count _ -> count + 1)
;;

let shared_facts_and_conflict_endpoints ~reads_fact snapshot =
  let facts, reversed =
    fold_shared_conflicts ~reads_fact snapshot ~init:[]
      ~f:(fun pairs (edge : World_memory_types.world_edge) ->
        (edge.from_fact_id, edge.to_fact_id) :: pairs)
  in
  facts, List.rev reversed
;;

let index_entry_readable_for_facts ~reads_keeper ~facts =
  let fact_tbl = lazy (index_facts facts) in
  let readable_fact_id id = Hashtbl.mem (Lazy.force fact_tbl) id in
  World_memory_types.index_entry_readable ~reads_keeper ~readable_fact_id
;;

let readable_index_entries ~reads_keeper ~facts (snapshot : World_memory_store.consistent_snapshot) =
  let reads_entry = index_entry_readable_for_facts ~reads_keeper ~facts in
  List.filter reads_entry snapshot.entries
;;

let of_snapshot ~reads_keeper (snapshot : World_memory_store.consistent_snapshot) change_log =
  let reads_fact = World_memory_types.fact_readable ~reads_keeper in
  let facts = List.filter reads_fact (shared_facts snapshot) in
  let fact_tbl = index_facts facts in
  let reads_entry =
    World_memory_types.index_entry_readable
      ~reads_keeper
      ~readable_fact_id:(Hashtbl.mem fact_tbl)
  in
  let visible_entries = List.filter reads_entry snapshot.entries in
  let readable_entry_ids = Hashtbl.create (max 16 (List.length visible_entries)) in
  List.iter
    (fun (entry : World_memory_types.index_entry) ->
       Hashtbl.replace readable_entry_ids entry.entry_id ())
    visible_entries;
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
  let log =
    match change_log with
    | Error err -> Log_unavailable err
    | Ok (events, (_max_seq : int)) ->
      log_of_events ~reads_fact ~readable_entry_ids snapshot events
  in
  { facts
  ; edges
  ; conflicts
  ; digest = World_memory_store.digest_for_reader ~reads_entry ~reads_fact snapshot
  ; index_count = List.length visible_entries
  ; log
  }
;;

(* The whole retained log: the newest page of it could hold only changes that
   this reader does not get. *)
let read_whole =
  World_memory_store.history_reader ~page:Tail ~limit:World_memory_store.max_change_log_rows
;;

let read ~reads_keeper ~base_path =
  read_whole ~base_path
  |> Result.map (function
    | None -> Missing
    | Some (snapshot, change_log) -> Available (of_snapshot ~reads_keeper snapshot change_log))
;;
