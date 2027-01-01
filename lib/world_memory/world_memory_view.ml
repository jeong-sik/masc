open World_memory_types
module Ids = Set_util.StringSet

type available =
  { facts : world_fact list
  ; edges : world_edge list
  ; digest : world_digest option
  ; last_committed_seq : (int, World_memory_db.error) result
  }

type t =
  | Missing
  | Available of available

let supporting_keepers (fact : world_fact) = keepers_of_provenance fact.provenance

let support_count (fact : world_fact) =
  List.length (proposals_of_provenance fact.provenance)
;;

let edges_between facts edges =
  let ids = Ids.of_list (List.map (fun (fact : world_fact) -> fact.fact_id) facts) in
  List.filter
    (fun (edge : world_edge) -> Ids.mem edge.from_fact_id ids && Ids.mem edge.to_fact_id ids)
    edges
;;

let contradictions ~facts edges =
  let contradicts (edge : world_edge) =
    match edge.kind with
    | Contradicts -> true
    | Supersedes | Refines -> false
  in
  match List.filter contradicts edges with
  | [] -> []
  | _ :: _ as edges -> edges_between facts edges
;;

(* Only the side receiving an ID must be on the page. Filtering both
   ends to the page would suppress the very links this read is for. *)
let peer_index ~selected ~endpoints rows =
  let module Map = Set_util.StringMap in
  let include_fact map (fact : world_fact) = Map.add fact.fact_id Ids.empty map in
  let add id peer map =
    match Map.find_opt id map with
    | None -> map
    | Some peers -> Map.add id (Ids.add peer peers) map
  in
  let both map row =
    let a, b = endpoints row in
    map |> add a b |> add b a
  in
  match selected, rows with
  | [], _ | _, [] -> Fun.const []
  | _ ->
    let peers = List.fold_left both (List.fold_left include_fact Map.empty selected) rows in
    fun (fact : world_fact) ->
      Option.fold ~none:[] ~some:Ids.elements (Map.find_opt fact.fact_id peers)
;;

let conflicting_ids ~facts ~selected edges =
  let endpoints (edge : world_edge) = edge.from_fact_id, edge.to_fact_id in
  peer_index ~selected ~endpoints (contradictions ~facts edges)
;;

let search_conflicting_ids ~selected (links : World_memory_rows.search_links) =
  if List.exists (fun (fact : world_fact) -> Ids.mem fact.fact_id links.unverified) selected
  then Error (World_memory_db.Invalid_state "Cannot verify a returned World fact's links.")
  else Ok (peer_index ~selected ~endpoints:Fun.id links.opposing)
;;

let of_snapshot ~reads_keeper (snapshot : World_memory_snapshot.t) change_log =
  let shown = World_memory_snapshot.for_history ~reads_keeper snapshot in
  let visible = shown.current in
  let facts = visible.visible_facts in
  { facts
  ; edges = edges_between facts snapshot.edges
  ; digest = World_memory_digest.of_visible visible
  ; last_committed_seq = Result.map (World_memory_changes.reader_head shown) change_log
  }
;;

let read_whole = World_memory_changes.history_reader ()

let read ~reads_keeper ~base_path =
  read_whole ~base_path
  |> Result.map (function
    | None -> Missing
    | Some (snapshot, change_log) -> Available (of_snapshot ~reads_keeper snapshot change_log))
;;
