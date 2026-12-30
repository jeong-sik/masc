let failure ~failure_class detail =
  Keeper_tool_execution.failure_data ~class_:failure_class ~message:detail
    (`Assoc ["ok", `Bool false; "error", `String detail])

type selector = Inventory | Index | Conflicts | Briefing | Search of string | Detail of string

let selector = function
  | `Assoc [] -> Some Inventory
  | `Assoc [ "view", `String "index" ] -> Some Index
  | `Assoc [ "view", `String "conflicts" ] -> Some Conflicts
  | `Assoc [ "view", `String "briefing" ] -> Some Briefing
  | `Assoc [ "query", `String query ] when String.trim query <> "" -> Some (Search query)
  | `Assoc [ "id", `String id ] when String.trim id <> "" -> Some (Detail id)
  | _ -> None

(* Both storage backends implement keeper_workspace_memory_read.toml. *)
let search_limit = World_memory_search.default_limit

(* The Curator has no World Memory briefing. *)
let no_digest_yet = `Assoc [ "status", `String "pending"; "briefing", `Null ]

(* A proposal names local facts at promotion time. Check their identities
   only for the requested page, after the World read transaction has closed.
   Share no source text, paths, IDs, counts or per-proposer breakdown. *)
let source_fields ~reads_keeper ~base_path facts =
  let module World = World_memory_types in
  let proposals (fact : World.world_fact) = World.proposals_of_provenance fact.provenance in
  let sources =
    List.concat_map proposals facts
    |> List.concat_map (fun (p : World.proposal) ->
      List.map (fun id -> p.keeper_id, id) p.source_fact_ids)
  in
  let module Sources = World_memory_sources in
  let observe, curator =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let observe = Workspace_memory_context.observe_originals ~base_path ~reads_keeper ~sources in
      let curator =
        if List.exists (fun (_, id) -> Keeper_memory_os_types.is_ordinary_memory_id id) sources
        then
          match Workspace_memory_ledger.read_curator_for_reader ~reads_keeper ~base_path with
          | Ok ledger -> Some (Sources.of_ledger ledger)
          | Error _ -> None
        else None
      in
      observe, curator)
  in
  let alignment fact =
    match Option.fold ~none:Sources.Unresolved ~some:(fun t -> Sources.alignment t fact) curator with
    | One_claim -> "one_claim"
    | Multiple_claims -> "multiple_claims"
    | In_conflict -> "in_conflict"
    | Unresolved -> "unresolved"
  in
  let of_proposal (p : World.proposal) =
    match p.source_fact_ids with
    | [] -> [ Workspace_memory_context.Unresolved ]
    | ids -> List.map (fun memory_id -> observe ~keeper_id:p.keeper_id ~memory_id) ids
  in
  let name = function
    | Workspace_memory_context.In_snapshot -> "exact_current"
    | Merged_or_revised -> "merged_or_revised"
    | Archived_by_molt -> "molted"
    | Not_in_snapshot -> "not_current"
    | Unresolved -> "unresolved"
  in
  fun fact ->
    let states = List.concat_map of_proposal (proposals fact) in
    [ "source_states", `List (List.map (fun state -> `String (name state)) (List.sort_uniq compare states))
    ; "curator_sources", `String (alignment fact)
    ]
;;

let handle_mvcc ~keeper_name ~reads_keeper ~base_path selection =
  let fact_json fact =
    World_memory_types.scrub_fact ~reads_keeper:(String.equal keeper_name) fact
    |> World_memory_types.world_fact_to_json
  in
  let ok_data json =
    Keeper_tool_execution.success_data
      (`Assoc [ "ok", `Bool true; "backend", `String "sqlite_wal_mvcc"; "workspace_memory", json ])
  in
  let err_of e =
    failure ~failure_class:Tool_result.Dependency_unavailable (World_memory_db.error_to_string e)
  in
  let with_snapshot project =
    match World_memory_snapshot.read ~base_path () with
    | Ok snapshot ->
      let visible =
        World_memory_snapshot.visible ~reads_keeper ~facts:snapshot.facts ~entries:snapshot.entries
      in
      ok_data (project visible snapshot.edges)
    | Error e -> err_of e
  in
  match selection with
  | Inventory ->
    with_snapshot (fun visible edges ->
      let facts = visible.visible_facts in
      let conflicts = World_memory_view.contradictions ~facts edges in
      let canonical_count =
        List.fold_left
          (fun n (f : World_memory_types.world_fact) -> if f.lifecycle = Canonical then n + 1 else n)
          0 facts
      in
      `Assoc
        [ "status", `String "available"
        ; "fact_count", `Int (List.length facts)
        ; "canonical_count", `Int canonical_count
        ; "conflict_count", `Int (List.length conflicts)
        ; "index_count", `Int (List.length visible.visible_entries)
        ; ( "digest"
          , Option.fold ~none:`Null ~some:World_memory_types.world_digest_to_json
              (World_memory_digest.of_visible visible) )
        ])
  | (Index | Conflicts) as view ->
    with_snapshot (fun visible edges ->
      let facts = visible.visible_facts in
      let conflicts = World_memory_view.contradictions ~facts edges in
      let endpoints (edge : World_memory_types.world_edge) =
        `Assoc
          [ "from_fact_id", `String edge.from_fact_id; "to_fact_id", `String edge.to_fact_id ]
      in
      let index =
        if view = Index then
          [ "claims", `List (List.map fact_json facts)
          ; "index", `List (List.map World_memory_types.index_entry_to_json visible.visible_entries)
          ]
        else []
      in
      `Assoc ([ "status", `String "available"; "conflicts", `List (List.map endpoints conflicts) ] @ index))
  | Briefing ->
    with_snapshot (fun visible _edges ->
      let status, briefing =
        match World_memory_digest.of_visible visible with
        | None -> "pending", `Null
        | Some digest -> "available", World_memory_types.world_digest_to_json digest
      in
      `Assoc [ "status", `String status; "briefing", briefing ])
  | Search query ->
    (match World_memory_search.find ~reads_keeper ~base_path ~query ~limit:search_limit with
     | Ok { hits; total_matches; all_terms_count } ->
       let facts =
         List.filter_map
           (function
             | World_memory_search.Fact_hit (_, fact) -> Some fact
             | Resource_hit _ -> None)
           hits
       in
       let fields = source_fields ~reads_keeper ~base_path facts in
       let hit_json = function
         | World_memory_search.Resource_hit row -> `Assoc (World_memory_types.search_hit_fields row)
         | Fact_hit (row, fact) ->
           `Assoc
             (World_memory_types.search_hit_fields row
              @ [ "revision", `Int fact.revision
                ; "updated_seq", `Int fact.updated_seq
                ; "lifecycle", `String (World_memory_types.lifecycle_to_string fact.lifecycle) ]
              @ fields fact)
       in
       ok_data
         (`Assoc
            [ "status", `String "available"
            ; "query", `String query
            ; "total_matches", `Int total_matches
            ; "all_terms_count", Json_encode.option (fun n -> `Int n) all_terms_count
            ; "query_truncated", `Bool (Option.is_none all_terms_count)
            ; "truncated", `Bool (total_matches > List.length hits)
            ; "semantic_verification", `String "not_performed"
            ; "matches", `List (List.map hit_json hits)
            ])
     | Error e -> err_of e)
  | Detail id ->
    let reads_fact = World_memory_snapshot.shared ~reads_keeper in
    (match
       World_memory_snapshot.read_fact_with_edges ~reads_fact ~base_path ~fact_id:id ()
     with
     | Ok None -> ok_data (`Assoc [ "found", `Bool false; "id", `String id ])
     | Ok (Some (fact, edges)) ->
       let fields = source_fields ~reads_keeper ~base_path [fact] in
       ok_data
         (`Assoc
            ([ "found", `Bool true
             ; "fact", fact_json fact
             ; "semantic_verification", `String "not_performed"
             ; "edges", `List (List.map World_memory_types.world_edge_to_json edges)
             ] @ fields fact))
     | Error e -> err_of e)

let handle_curator ~reads_keeper ~base_path selection =
  let module View = Workspace_memory_ledger_view in
  let read () =
    match selection with
    | Inventory -> View.inventory ~reads_keeper ~base_path ()
    | Index -> View.summary ~reads_keeper ~base_path
    | Conflicts -> View.conflicts ~reads_keeper ~base_path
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
      "Expected {}, a nonblank query, a nonblank id, or view=conflicts|index|briefing. Use one selector"
  | Some selection ->
    let read ~reads_keeper =
      match Workspace_memory_ledger.read_source ~base_path with
      | Ok World_database -> handle_mvcc ~keeper_name ~reads_keeper ~base_path selection
      | Ok Curator_ledger -> handle_curator ~reads_keeper ~base_path selection
      | Error detail -> failure ~failure_class:Tool_result.Dependency_unavailable detail
    in
    match Workspace_memory_visibility.with_confirmed_reader
            ~resolve:(fun () -> Keeper_access.turn_reader keeper_name) read with
    | Ok answer -> answer
    | Error _ -> failure ~failure_class:Tool_result.Dependency_unavailable
        "Cannot confirm access to this shared memory view."
