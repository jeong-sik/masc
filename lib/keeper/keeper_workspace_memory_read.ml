let failure ~failure_class detail =
  Keeper_tool_execution.failure_data ~class_:failure_class ~message:detail
    (`Assoc ["ok", `Bool false; "error", `String detail])

type selector = Inventory | Index | Briefing | Search of string | Detail of string

let selector = function
  | `Assoc [] -> Some Inventory
  | `Assoc [ "view", `String "index" ] -> Some Index
  | `Assoc [ "view", `String "briefing" ] -> Some Briefing
  | `Assoc [ "query", `String query ] when String.trim query <> "" -> Some (Search query)
  | `Assoc [ "id", `String id ] when String.trim id <> "" -> Some (Detail id)
  | _ -> None

(* Both storage backends implement keeper_workspace_memory_read.toml. *)
let search_limit = 5

(* The briefing is the World Memory digest. The World store has not rendered
   one yet, or there is no World store. *)
let no_digest_yet = `Assoc [ "status", `String "pending"; "briefing", `Null ]

let handle_mvcc ~keeper_name ~reads_keeper ~base_path selection =
  let fact_json fact =
    World_memory_types.scrub_fact ~reads_keeper:(String.equal keeper_name) fact
    |> World_memory_types.world_fact_to_json
  in
  let reads_fact (fact : World_memory_types.world_fact) =
    (not (World_memory_types.is_private_scope fact.scope))
    && World_memory_types.fact_readable ~reads_keeper fact
  in
  let ok_data json =
    Keeper_tool_execution.success_data
      (`Assoc [ "ok", `Bool true; "backend", `String "sqlite_wal_mvcc"; "workspace_memory", json ])
  in
  let err_of e =
    failure ~failure_class:Tool_result.Dependency_unavailable (World_memory_store.error_to_string e)
  in
  let with_snapshot project =
    match World_memory_store.read_snapshot ~include_inactive:false ~base_path () with
    | Ok snapshot -> ok_data (project snapshot)
    | Error e -> err_of e
  in
  match selection with
  | Inventory ->
    with_snapshot (fun snapshot ->
      let facts, conflict_count = World_memory_view.shared_facts_and_conflict_count ~reads_fact snapshot in
      let reads_entry = World_memory_view.index_entry_readable_for_facts ~reads_keeper ~facts in
      let visible_entries = List.filter reads_entry snapshot.entries in
      let canonical_count =
        List.fold_left
          (fun n (f : World_memory_types.world_fact) -> if f.lifecycle = Canonical then n + 1 else n)
          0 facts
      in
      `Assoc
        [ "status", `String "available"
        ; "fact_count", `Int (List.length facts)
        ; "canonical_count", `Int canonical_count
        ; "conflict_count", `Int conflict_count
        ; "index_count", `Int (List.length visible_entries)
        ; ( "digest"
          , Option.fold ~none:`Null ~some:World_memory_types.world_digest_to_json
              (World_memory_store.digest_for_reader ~reads_entry ~reads_fact snapshot) )
        ])
  | Index ->
    with_snapshot (fun snapshot ->
      let facts, conflicts =
        World_memory_view.shared_facts_and_conflict_endpoints ~reads_fact snapshot
      in
      let visible_entries = World_memory_view.readable_index_entries ~reads_keeper ~facts snapshot in
      let endpoints (from_fact_id, to_fact_id) =
        `Assoc [ "from_fact_id", `String from_fact_id; "to_fact_id", `String to_fact_id ]
      in
      `Assoc
        [ "status", `String "available"
        ; "claims", `List (List.map fact_json facts)
        ; "conflicts", `List (List.map endpoints conflicts)
        ; "index", `List (List.map World_memory_types.index_entry_to_json visible_entries)
        ])
  | Briefing ->
    with_snapshot (fun snapshot ->
      let facts, (_ : int) = World_memory_view.shared_facts_and_conflict_count ~reads_fact snapshot in
      let reads_entry = World_memory_view.index_entry_readable_for_facts ~reads_keeper ~facts in
      let status, briefing =
        match World_memory_store.digest_for_reader ~reads_entry ~reads_fact snapshot with
        | None -> "pending", `Null
        | Some digest -> "available", World_memory_types.world_digest_to_json digest
      in
      `Assoc [ "status", `String status; "briefing", briefing ])
  | Search query ->
    (match World_memory_store.search_fts ~reads_keeper ~reads_fact ~base_path ~query ~limit:search_limit with
     | Ok hits ->
       ok_data
         (`Assoc
            [ "status", `String "available"
            ; "query", `String query
            ; "total_matches", `Int (List.length hits)
            ; "matches", `List (List.map World_memory_types.search_hit_to_json hits)
            ])
     | Error e -> err_of e)
  | Detail id ->
    (match
       World_memory_store.read_fact_with_edges ~include_inactive:false ~reads_fact ~base_path
         ~fact_id:id ()
     with
     | Ok None -> ok_data (`Assoc [ "found", `Bool false; "id", `String id ])
     | Ok (Some (fact, edges)) ->
       ok_data
         (`Assoc
            [ "found", `Bool true
            ; "fact", fact_json fact
            ; "edges", `List (List.map World_memory_types.world_edge_to_json edges)
            ])
     | Error e -> err_of e)

let handle_curator ~reads_keeper ~base_path selection =
  let module View = Workspace_memory_ledger_view in
  let read () =
    match selection with
    | Inventory -> View.inventory ~reads_keeper ~base_path ()
    | Index -> View.summary ~reads_keeper ~base_path
    | Briefing -> Ok no_digest_yet
    | Search query -> View.search ~reads_keeper ~base_path ~query ~limit:search_limit
    | Detail id -> View.detail ~reads_keeper ~base_path ~id
  in
  match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ read with
  | Ok json -> Keeper_tool_execution.success_data
      (`Assoc ["ok", `Bool true; "workspace_memory", json])
  | Error detail -> failure ~failure_class:Tool_result.Dependency_unavailable detail

let handle ~keeper_name ~base_path ~args =
  match selector args with
  | None ->
    failure ~failure_class:Tool_result.Policy_rejection
      "Expected {}, a nonblank query, a nonblank id, or view=index|briefing; use one selector"
  | Some selection ->
    let reads_keeper = Keeper_access.reads_in_turn_of keeper_name in
    match Workspace_memory_ledger.read_source ~base_path with
    | Ok World_database -> handle_mvcc ~keeper_name ~reads_keeper ~base_path selection
    | Ok Curator_ledger -> handle_curator ~reads_keeper ~base_path selection
    | Error detail -> failure ~failure_class:Tool_result.Dependency_unavailable detail
