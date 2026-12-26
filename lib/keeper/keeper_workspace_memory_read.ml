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

let is_shared_workspace_scope scope = not (World_memory_types.is_private_scope scope)

let handle_mvcc ~keeper_name ~base_path selection =
  let scrub_fact =
    World_memory_types.scrub_fact ~reads_keeper:(String.equal keeper_name)
  in
  let ok_data json =
    Keeper_tool_execution.success_data
      (`Assoc [ "ok", `Bool true; "backend", `String "sqlite_wal_mvcc"; "workspace_memory", json ])
  in
  let err_of e =
    failure ~failure_class:Tool_result.Dependency_unavailable (World_memory_store.error_to_string e)
  in
  match selection with
  | Inventory ->
    (match World_memory_store.read_snapshot ~include_inactive:false ~base_path () with
     | Ok { facts; entries; digest = digest_opt; _ } ->
       let shared_facts =
         List.filter
           (fun (f : World_memory_types.world_fact) ->
              not (World_memory_types.is_private_scope f.scope))
           facts
       in
       let canonical_count =
         List.length
           (List.filter
              (fun (f : World_memory_types.world_fact) -> f.lifecycle = Canonical)
              shared_facts)
       in
       ok_data
         (`Assoc
            [ "status", `String "available"
            ; "fact_count", `Int (List.length shared_facts)
            ; "canonical_count", `Int canonical_count
            ; "index_count", `Int (List.length entries)
            ; ( "digest"
              , Option.fold ~none:`Null ~some:World_memory_types.world_digest_to_json digest_opt )
            ])
     | Error e -> err_of e)
  | Index ->
    (match World_memory_store.read_snapshot ~include_inactive:false ~base_path () with
     | Ok { facts; entries; _ } ->
       let shared_facts =
         facts
         |> List.filter (fun (f : World_memory_types.world_fact) ->
              is_shared_workspace_scope f.scope)
         |> List.map scrub_fact
       in
       ok_data
         (`Assoc
            [ "status", `String "available"
            ; "claims", `List (List.map World_memory_types.world_fact_to_json shared_facts)
            ; "index", `List (List.map World_memory_types.index_entry_to_json entries)
            ])
     | Error e -> err_of e)
  | Briefing ->
    (match World_memory_store.latest_digest ~base_path with
     | Ok None -> ok_data (`Assoc [ "status", `String "pending"; "briefing", `Null ])
     | Ok (Some digest) ->
       ok_data
         (`Assoc
            [ "status", `String "available"
            ; "briefing", World_memory_types.world_digest_to_json digest
            ])
     | Error e -> err_of e)
  | Search query ->
    (match World_memory_store.search_fts ~base_path ~query ~limit:search_limit with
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
       World_memory_store.read_fact_with_edges ~include_inactive:false
         ~visible_scope:is_shared_workspace_scope ~base_path ~fact_id:id ()
     with
     | Ok None -> ok_data (`Assoc [ "found", `Bool false; "id", `String id ])
     | Ok (Some (fact, _edges)) when not (is_shared_workspace_scope fact.scope) ->
       ok_data (`Assoc [ "found", `Bool false; "id", `String id ])
     | Ok (Some (fact, edges)) ->
       let scrubbed = scrub_fact fact in
       ok_data
         (`Assoc
            [ "found", `Bool true
            ; "fact", World_memory_types.world_fact_to_json scrubbed
            ; "edges", `List (List.map World_memory_types.world_edge_to_json edges)
            ])
     | Error e -> err_of e)

let handle_curator ~base_path selection =
  let module View = Workspace_memory_ledger_view in
  let read () =
    match selection with
    | Inventory -> View.inventory ~base_path ()
    | Index -> View.summary ~base_path
    | Briefing -> View.briefing ~base_path ()
    | Search query -> View.search ~base_path ~query ~limit:search_limit
    | Detail id -> View.detail ~base_path ~id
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
    match Workspace_memory_ledger.read_source ~base_path with
    | Ok World_database -> handle_mvcc ~keeper_name ~base_path selection
    | Ok Curator_ledger -> handle_curator ~base_path selection
    | Error detail -> failure ~failure_class:Tool_result.Dependency_unavailable detail
