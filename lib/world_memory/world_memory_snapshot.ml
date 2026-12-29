open Result.Syntax
open World_memory_types

type t =
  { facts : world_fact list
  ; edges : world_edge list
  ; entries : index_entry list
  ; digest : world_digest option
  }

let empty = { facts = []; edges = []; entries = []; digest = None }

let on_db ~include_inactive db =
  let* facts = World_memory_rows.facts ~include_inactive db in
  let* edges = World_memory_rows.edges db in
  let* entries = World_memory_rows.index db in
  let+ digest = World_memory_rows.latest_digest db in
  { facts; edges; entries; digest }
;;

(* Share only raw immutable rows. The same database version can serve
   several Keepers, or one Keeper before and after a change of rights. *)
let read_active =
  World_memory_db.cached_reader ~load:(on_db ~include_inactive:false) ~cacheable:(Fun.const true)
;;

let read ?(include_inactive = false) ~base_path () =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let+ snapshot =
      if include_inactive
      then World_memory_db.read ~base_path (on_db ~include_inactive)
      else read_active ~base_path
    in
    Option.value snapshot ~default:empty)
;;

let shared ~reads_keeper (fact : world_fact) =
  not (is_private_scope fact.scope) && fact_readable ~reads_keeper fact
;;

let active (fact : world_fact) = is_active_lifecycle fact.lifecycle

let active_shared ~reads_keeper facts =
  List.filter (fun fact -> active fact && shared ~reads_keeper fact) facts
;;

let shared_facts ~reads_keeper facts =
  active_shared ~reads_keeper:(Workspace_memory_visibility.for_projection ~reads_keeper) facts
;;

type visible =
  { visible_facts : world_fact list
  ; visible_entries : index_entry list
  }

let with_entries ~reads_keeper ~entries visible_facts =
  let visible_entries =
    List.filter (index_entry_readable ~reads_keeper ~facts:visible_facts) entries
  in
  { visible_facts; visible_entries }
;;

let visible ~reads_keeper ~facts ~entries =
  let reads_keeper = Workspace_memory_visibility.for_projection ~reads_keeper in
  active_shared ~reads_keeper facts |> with_entries ~reads_keeper ~entries
;;

type readable_history =
  { current : visible
  ; retired : world_fact list
  }

let for_history ~reads_keeper (snapshot : t) =
  let reads_keeper = Workspace_memory_visibility.for_projection ~reads_keeper in
  let current, retired = List.filter (shared ~reads_keeper) snapshot.facts |> List.partition active in
  { current = with_entries ~reads_keeper ~entries:snapshot.entries current; retired }
;;

let readable_edges db ~reads_fact ~fact_id =
  let* edges = World_memory_rows.edges ~fact_id db in
  let+ kept =
    List.fold_left
      (fun kept (edge : world_edge) ->
         let* kept = kept in
         let other =
           if String.equal edge.from_fact_id fact_id then edge.to_fact_id else edge.from_fact_id
         in
         let+ other = World_memory_rows.fact db ~fact_id:other in
         if Option.exists reads_fact other then edge :: kept else kept)
      (Ok []) edges
  in
  List.rev kept
;;

let read_fact_with_edges ?(include_inactive = false) ~reads_fact ~base_path ~fact_id () =
  let reads_fact (fact : world_fact) =
    (include_inactive || is_active_lifecycle fact.lifecycle) && reads_fact fact
  in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let+ found =
      World_memory_db.read ~base_path (fun db ->
        let* fact = World_memory_rows.fact db ~fact_id in
        match fact with
        | Some fact when reads_fact fact ->
          let+ edges = readable_edges db ~reads_fact ~fact_id in
          Some (fact, edges)
        | Some _ | None -> Ok None)
    in
    Option.join found)
;;
