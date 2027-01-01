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

let conflicting_ids ~facts edges =
  let module Map = Set_util.StringMap in
  let add id peer =
    Map.update id (fun previous ->
      Some (Ids.add peer (Option.value previous ~default:Ids.empty)))
  in
  let peers =
    List.fold_left (fun map (edge : world_edge) ->
      map |> add edge.from_fact_id edge.to_fact_id |> add edge.to_fact_id edge.from_fact_id)
      Map.empty (contradictions ~facts edges)
  in
  fun (fact : world_fact) ->
    Option.fold ~none:[] ~some:Ids.elements (Map.find_opt fact.fact_id peers)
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
