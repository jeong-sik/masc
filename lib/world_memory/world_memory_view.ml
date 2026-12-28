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

(* The newest change that this reader gets, [0] when there is none. A change of
   a record that it may not read leaves the answer where it was. *)
let last_seq_for_reader ~reads_keeper snapshot events =
  let change_of = World_memory_changes.change_for_reader ~reads_keeper snapshot in
  List.filter
    (fun event ->
       match change_of event with
       | Private_change | Missing_change_evidence -> false
       | Claim_added _ | Claim_updated _ | Claim_retracted _ | Shared_edge _ | Shared_index -> true)
    events
  |> World_memory_change_log.head
;;

let of_snapshot ~reads_keeper (snapshot : World_memory_snapshot.t) change_log =
  let facts = World_memory_snapshot.shared_facts ~reads_keeper snapshot.facts in
  { facts
  ; edges = edges_between facts snapshot.edges
  ; digest = World_memory_digest.for_reader ~reads_keeper snapshot
  ; last_committed_seq = Result.map (last_seq_for_reader ~reads_keeper snapshot) change_log
  }
;;

let read_whole = World_memory_changes.history_reader ()

let read ~reads_keeper ~base_path =
  read_whole ~base_path
  |> Result.map (function
    | None -> Missing
    | Some (snapshot, change_log) -> Available (of_snapshot ~reads_keeper snapshot change_log))
;;
