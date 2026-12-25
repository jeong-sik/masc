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

let of_snapshot (snapshot : World_memory_store.consistent_snapshot) last_committed_seq =
  (* Never leak keeper-private scoped facts into workspace-shared World Memory views. *)
  let facts =
    List.filter
      (fun (f : World_memory_types.world_fact) ->
         not (World_memory_types.is_private_scope f.scope))
      snapshot.facts
  in
  let fact_tbl : (string, World_memory_types.world_fact) Hashtbl.t =
    Hashtbl.create (max 16 (List.length facts))
  in
  List.iter
    (fun (f : World_memory_types.world_fact) -> Hashtbl.replace fact_tbl f.fact_id f)
    facts;
  let edges =
    List.filter
      (fun (e : World_memory_types.world_edge) ->
         Hashtbl.mem fact_tbl e.from_fact_id && Hashtbl.mem fact_tbl e.to_fact_id)
      snapshot.edges
  in
  let conflicts =
    List.filter_map
      (fun (e : World_memory_types.world_edge) ->
         match e.kind with
         | World_memory_types.Contradicts ->
           Some
             { from_fact_id = e.from_fact_id
             ; to_fact_id = e.to_fact_id
             ; reason = e.reason
             ; members =
                 List.filter_map
                   (Hashtbl.find_opt fact_tbl)
                   [ e.from_fact_id; e.to_fact_id ]
             }
         | Supersedes | Refines -> None)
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
