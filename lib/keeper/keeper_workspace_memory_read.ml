let failure ~failure_class detail =
  Keeper_tool_execution.failure_data ~class_:failure_class ~message:detail
    (`Assoc ["ok", `Bool false; "error", `String detail])

type selector = Inventory | Index | Conflicts | Briefing | Search of string | Detail of string

let selector = function
  | `Assoc [] -> Some Inventory
  | `Assoc [ "view", `String "index" ] -> Some Index
  | `Assoc [ "view", `String "conflicts" ] -> Some Conflicts
  | `Assoc [ "view", `String "briefing" ] -> Some Briefing
  | `Assoc [ "query", value ] ->
    Argument_shape.read Argument_shape.text "query" value
    |> Result.to_option |> Option.map (fun query -> Search query)
  | `Assoc [ "id", `String id ] when String.trim id <> "" -> Some (Detail id)
  | _ -> None

(* A question waits for a model, so it is no lookup of one synchronous read. *)
type request = Look_up of selector | Ask of string

let request = function
  | `Assoc [ "question", value ] ->
    Argument_shape.read Argument_shape.text "question" value
    |> Result.to_option |> Option.map (fun question -> Ask question)
  | args -> Option.map (fun selection -> Look_up selection) (selector args)

(* Both storage backends implement the lookups of
   keeper_workspace_memory_read.toml. *)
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

(* Version and direct conflicts of a shared fact at the same read.
   The IDs are pointers to check, never additional search or model hits. *)
let version_fields ~conflicting_fact_ids (fact : World_memory_types.world_fact) =
  [ "revision", `Int fact.revision
  ; "updated_seq", `Int fact.updated_seq
  ; "lifecycle", `String (World_memory_types.lifecycle_to_string fact.lifecycle)
  ; "conflicting_fact_ids", `List (List.map (fun id -> `String id) conflicting_fact_ids)
  ]
;;

let world_data json =
  Keeper_tool_execution.success_data
    (`Assoc [ "ok", `Bool true; "backend", `String "sqlite_wal_mvcc"; "workspace_memory", json ])
;;

let world_error e =
  (* The decoder can fail before projection. A storage diagnostic can
     contain an unknown value from a record this Keeper may never see. *)
  let safe = match e with
    | World_memory_db.Invalid_state _ -> World_memory_db.Invalid_state "Cannot verify the World records."
    | Db_unavailable _ -> World_memory_db.Db_unavailable "Cannot read the World store."
  in
  failure ~failure_class:Tool_result.Dependency_unavailable (World_memory_db.error_to_string safe)
;;

let handle_mvcc ~keeper_name ~reads_keeper ~base_path selection =
  let fact_json fact =
    World_memory_types.scrub_fact ~reads_keeper:(String.equal keeper_name) fact
    |> World_memory_types.world_fact_to_json
  in
  let with_snapshot project =
    match World_memory_snapshot.read ~base_path () with
    | Ok snapshot ->
      let visible =
        World_memory_snapshot.visible ~reads_keeper ~facts:snapshot.facts ~entries:snapshot.entries
      in
      world_data (project visible snapshot.edges)
    | Error e -> world_error e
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
     | Ok { terms; hits; total_matches; all_terms_count } ->
       let facts =
         List.filter_map
           (function
             | World_memory_search.Fact_hit (_, fact) -> Some fact
             | Resource_hit _ -> None)
           hits
       in
       let fields = source_fields ~reads_keeper ~base_path facts in
       let positions =
         List.map (function
           | World_memory_search.Resource_hit row | Fact_hit (row, _) -> row.matched_terms) hits
         |> Workspace_memory_terms.positions terms
       in
       let hit_json = function
         | World_memory_search.Resource_hit row -> `Assoc (World_memory_types.search_hit_fields row)
         | Fact_hit (row, fact) ->
           `Assoc
             (World_memory_types.search_hit_fields row
              @ version_fields ~conflicting_fact_ids:row.conflicting_fact_ids fact
              @ fields fact)
       in
       world_data
         (`Assoc
            ([ "status", `String "available"
            ; "query", `String query
            ; "total_matches", `Int total_matches
            ; "all_terms_count", Json_encode.option (fun n -> `Int n) all_terms_count
            ; "query_truncated", `Bool (Option.is_none all_terms_count)
            ; "truncated", `Bool (total_matches > List.length hits)
            ; "semantic_verification", `String "not_performed"
            ; "matches", `List (List.map hit_json hits)
            ] @ Workspace_memory_terms.position_fields positions
              @ Workspace_memory_terms.search_fields ~query terms))
     | Error e -> world_error e)
  | Detail id when not (World_memory_types.is_world_fact_id id) ->
    Keeper_tool_execution.refused
      "Use a full World fact ID. If you know the claim, search its words with query and check the \
       world_fact before copying its target_id. With only a prefix, ask for the complete ID."
  | Detail id ->
    let reads_fact = World_memory_snapshot.shared ~reads_keeper in
    (match
       World_memory_snapshot.read_fact_with_edges ~reads_fact ~base_path ~fact_id:id ()
     with
     | Ok None -> world_data (`Assoc [ "found", `Bool false; "id", `String id ])
     | Ok (Some (fact, edges)) ->
       let fields = source_fields ~reads_keeper ~base_path [fact] in
       world_data
         (`Assoc
            ([ "found", `Bool true
             ; "fact", fact_json fact
             ; "semantic_verification", `String "not_performed"
             ; "edges", `List (List.map World_memory_types.world_edge_to_json edges)
             ] @ fields fact))
     | Error e -> world_error e)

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

let confirmed ~keeper_name read =
  match
    Workspace_memory_visibility.with_confirmed_reader
      ~resolve:(fun () -> Keeper_access.turn_reader keeper_name)
      read
  with
  | Ok answer -> answer
  | Error reason ->
    (* The reason is about the access records and names no memory. The Keeper
       can do nothing about it, the operator can. *)
    Log.Keeper.warn ~keeper_name "shared memory access not confirmed: %s" reason;
    Error
      (failure ~failure_class:Tool_result.Dependency_unavailable
         "Cannot confirm access to this shared memory view.")
;;

let shared_snapshot ~reads_keeper ~base_path =
  match Workspace_memory_ledger.read_source ~base_path with
  | Error detail -> Error (failure ~failure_class:Tool_result.Dependency_unavailable detail)
  | Ok Curator_ledger ->
    Error
      (failure ~failure_class:Tool_result.Dependency_unavailable
         "This workspace has no World Memory to ask about yet. query and view read the Curator ledger.")
  | Ok World_database ->
    (match World_memory_snapshot.read ~base_path () with
     | Ok snapshot ->
       let facts = World_memory_snapshot.shared_facts ~reads_keeper snapshot.facts in
       Ok (facts, snapshot.edges)
     | Error e -> Error (world_error e))
;;

(* The model takes seconds. A fact can end, change or leave this Keeper's
   reach meanwhile, so what is shown comes from a second read with the rights
   of that moment. *)
let rows_now ~keeper_name ~base_path (picked : World_memory_types.world_fact list) =
  confirmed ~keeper_name (fun ~reads_keeper ->
    let open Result.Syntax in
    let+ facts, edges = shared_snapshot ~reads_keeper ~base_path in
    let conflicting_ids = World_memory_view.conflicting_ids ~facts edges in
    let now =
      List.fold_left
        (fun found (fact : World_memory_types.world_fact) ->
           Set_util.StringMap.add fact.fact_id fact found)
        Set_util.StringMap.empty facts
    in
    let current =
      List.filter_map
        (fun (fact : World_memory_types.world_fact) -> Set_util.StringMap.find_opt fact.fact_id now)
        picked
    in
    let fields = source_fields ~reads_keeper ~base_path current in
    List.map
      (fun (fact : World_memory_types.world_fact) ->
         `Assoc
           ([ ( "entry_type"
              , `String (World_memory_types.fts_entry_kind_to_string World_memory_types.Fts_world_fact) )
            ; "target_id", `String fact.fact_id
            ; "body", `String fact.claim
            ]
            @ version_fields ~conflicting_fact_ids:(conflicting_ids fact) fact
            @ fields fact))
      current)
;;

(* Rights alone. A memory that ended meanwhile is no secret from this Keeper,
   and [rows_now] leaves it out. Rights that cannot be read count as lost. *)
let may_send ~keeper_name facts =
  match
    confirmed ~keeper_name (fun ~reads_keeper ->
      Ok (List.for_all (World_memory_snapshot.shared ~reads_keeper) facts))
  with
  | Ok readable -> readable
  | Error (_ : Keeper_tool_execution.t) -> false
;;

let answer_question ~keeper_name ~base_path question =
  let open Result.Syntax in
  let* facts = confirmed ~keeper_name (fun ~reads_keeper ->
    Result.map fst (shared_snapshot ~reads_keeper ~base_path)) in
  let* picked =
    Workspace_memory_reader.pick
      ~keeper_name
      ~base_path
      ~may_send:(may_send ~keeper_name)
      ~question
      facts
    |> Result.map_error (fun refusal ->
      failure
        ~failure_class:
          (match refusal with
           | Workspace_memory_reader.Too_large -> Tool_result.Policy_rejection
           | Lane_off | No_model | Every_model_resting | Access_changed | No_answer
           | Instructions_unreadable ->
             Tool_result.Dependency_unavailable)
        (Workspace_memory_reader.refusal_text refusal))
  in
  let+ rows =
    match picked with
    | [] -> Ok []
    | _ :: _ -> rows_now ~keeper_name ~base_path picked
  in
  world_data
    (`Assoc
       [ "status", `String "available"
       ; "question", `String question
       ; "read_count", `Int (List.length facts)
       ; "left_since_count", `Int (List.length picked - List.length rows)
       ; "semantic_verification", `String "not_performed"
       ; "matches", `List rows
       ])
;;

let handle ~keeper_name ~base_path ~args =
  match request args with
  | None ->
    failure ~failure_class:Tool_result.Policy_rejection
      "Expected {}, a nonblank question, a nonblank query, a nonblank id, or view=conflicts|index|briefing. Use one selector"
  | Some (Ask question) ->
    (match answer_question ~keeper_name ~base_path question with
     | Ok answer | Error answer -> answer)
  | Some (Look_up selection) ->
    let read ~reads_keeper =
      Ok
        (match Workspace_memory_ledger.read_source ~base_path with
         | Ok World_database -> handle_mvcc ~keeper_name ~reads_keeper ~base_path selection
         | Ok Curator_ledger -> handle_curator ~reads_keeper ~base_path selection
         | Error detail -> failure ~failure_class:Tool_result.Dependency_unavailable detail)
    in
    match confirmed ~keeper_name read with Ok answer | Error answer -> answer

type captured_hit =
  { position : int
  ; fact : World_memory_fact_history.captured
  ; matched_terms : Workspace_memory_terms.evidence
  }

type captured =
  | By_id of World_memory_fact_history.captured
  | Search_page of
      { query : string
      ; all_terms_count : int option
      ; all_terms_positions : int list option
      ; facts : captured_hit list
      }
  | Question_page of
      { question : string
      ; read_count : int
      ; left_since_count : int
      ; facts : World_memory_fact_history.captured list
      }

let captured ~input ~payload =
  let module World = World_memory_types in
  let open Option.Syntax in
  let fields = function `Assoc fields -> Some fields | _ -> None in
  let get key fields = List.assoc_opt key fields in
  let nested key obj = Option.bind (get key obj) fields in
  let text key obj = match get key obj with Some (`String value) -> Some value | _ -> None in
  let positive key obj = match get key obj with Some (`Int n) when n > 0 -> Some n | _ -> None in
  let fact ~id ~body row =
    let* fact_id = text id row in
    let* claim = text body row in
    let* revision = positive "revision" row in
    let* updated_seq = positive "updated_seq" row in
    let* lifecycle = Option.bind (text "lifecycle" row) World.lifecycle_of_string in
    if World.is_world_fact_id fact_id && String.trim claim <> "" && World.is_active_lifecycle lifecycle
    then Some {World_memory_fact_history.fact_id; claim; revision; updated_seq}
    else None
  in
  let distinct_fact seen row =
    let* hit = fact ~id:"target_id" ~body:"body" row in
    if Set_util.StringSet.mem hit.fact_id seen then None
    else Some (hit, Set_util.StringSet.add hit.fact_id seen)
  in
  let rec picks seen facts = function
    | [] -> Some (List.rev facts)
    | item :: rest ->
      let* row = fields item in
      let* kind = Option.bind (text "entry_type" row) World.fts_entry_kind_of_string in
      (match kind with
       | Fts_indexed _ -> None
       | Fts_world_fact ->
         let* hit, seen = distinct_fact seen row in
         if List.exists (fun key -> List.mem_assoc key row) ["matched_terms"; "selection_use"; "scope"]
         then None
         else picks seen (hit :: facts) rest)
  in
  let rec page terms complete positions seen facts = function
    | [] -> if facts = [] then None else Some (List.rev facts)
    | (position, item) :: rest ->
      let* row = fields item in
      let* kind = Option.bind (text "entry_type" row) World.fts_entry_kind_of_string in
      let partial = match positions with
        | Some indices -> not (List.mem position indices)
        | None -> Option.fold ~none:false ~some:(fun n -> position >= n) complete in
      let* matched_terms = Workspace_memory_terms.recorded terms ~partial row in
      let* () = match positions, partial, matched_terms with
        | Some _, true, Omitted -> None
        | None, _, _ | Some _, false, _ | Some _, true, Matched _ -> Some () in
      match kind with
      | Fts_indexed _ -> page terms complete positions seen facts rest
      | Fts_world_fact ->
        let* hit, seen = distinct_fact seen row in
        page terms complete positions seen ({ position; fact = hit; matched_terms } :: facts) rest
  in
  let* result = fields payload in
  let* memory = nested "workspace_memory" result in
  if get "ok" result <> Some (`Bool true) || text "backend" result <> Some "sqlite_wal_mvcc"
  then None
  else
    match request input with
    | Some (Ask question) ->
      (match get "matches" memory, get "read_count" memory, get "left_since_count" memory with
       | Some (`List rows), Some (`Int read_count), Some (`Int left_since_count)
         when text "status" memory = Some "available" && text "question" memory = Some question
              && text "semantic_verification" memory = Some "not_performed"
              && not (List.exists (fun key -> List.mem_assoc key memory)
                        ["query"; "total_matches"; "all_terms_count"; "all_terms_positions"; "found"; "fact"])
              && left_since_count >= 0 && read_count >= left_since_count
              && List.length rows <= read_count - left_since_count ->
         let* facts = picks Set_util.StringSet.empty [] rows in
         Some (Question_page {question; read_count; left_since_count; facts})
       | _ -> None)
    | Some (Look_up (Detail id)) ->
      let* row = nested "fact" memory in
      let* scope = text "scope" row in
      let* hit = fact ~id:"fact_id" ~body:"claim" row in
      (match World.scope_of_string scope, get "edges" memory with
       | Ok (Shared _), Some (`List _)
         when get "found" memory = Some (`Bool true) && not (List.mem_assoc "question" memory)
              && String.equal hit.fact_id id -> Some (By_id hit)
       | (Ok (Shared _ | Private _) | Error _), _ -> None)
    | Some (Look_up (Search query)) ->
      (match get "matches" memory, get "total_matches" memory with
       | Some (`List rows), Some (`Int total)
         when text "status" memory = Some "available" && text "query" memory = Some query
              && not (List.mem_assoc "question" memory) && List.length rows = min search_limit total
              && get "truncated" memory = Some (`Bool (total > List.length rows)) ->
         let* all_terms_count =
           match get "query_truncated" memory, get "all_terms_count" memory with
           | Some (`Bool true), Some `Null -> Some None
           | Some (`Bool false), Some (`Int n) when n >= 0 && n <= total -> Some (Some n)
           | _ -> None
         in
         let* terms = Workspace_memory_terms.recorded_world ~query memory in
         let* all_terms_positions = Workspace_memory_terms.recorded_positions
             ~total ~shown:(List.length rows) ~complete:all_terms_count memory in
         let* facts =
           page terms all_terms_count all_terms_positions
             Set_util.StringSet.empty [] (List.mapi (fun i row -> i, row) rows)
         in
         Some (Search_page {query; all_terms_count; all_terms_positions; facts})
       | _ -> None)
    | None | Some (Look_up (Inventory | Index | Conflicts | Briefing)) -> None
;;
