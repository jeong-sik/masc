module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope
module Cur = Keeper_memory_os_current
module Types = Keeper_memory_os_types
module Events = Keeper_memory_os_events

module Diff_query = Memory_diff_projection

let error_result ?field code message =
  Error (Env.error_status code, Env.error_json ?field ~code message)
;;

let rfc3339_of_unix ts =
  match Ptime.of_float_s ts with
  | Some p -> Ptime.to_rfc3339 ~tz_offset_s:0 p
  | None -> ""
;;

type heat_stats =
  { retrieved_count : int
  ; last_retrieved_at : float option
  ; heat : Diff_query.retrieval_heat
  }

type event_heat_table =
  { by_memory_id : (string, int * float) Hashtbl.t
  ; total_events : int
  ; unreadable_events : int
  }

let read_event_heat_table ?(wanted = fun _ -> true) ~keepers_dir ~keeper_id () =
  let by_memory_id = Hashtbl.create 64 in
  let record (total, unreadable) = function
    | Error _ -> total, unreadable + 1
    | Ok (ev : Events.event) ->
      if wanted ev.memory_id then (
        let count, last =
          Option.value ~default:(0, ev.recorded_at)
            (Hashtbl.find_opt by_memory_id ev.memory_id)
        in
        Hashtbl.replace by_memory_id ev.memory_id (count + 1, max last ev.recorded_at));
      total + 1, unreadable
  in
  Events.fold_with_tail ~keepers_dir ~keeper_id ~init:(0, 0) ~f:record
  |> Result.map (fun ((total_events, unreadable_events), tail) ->
       { by_memory_id; total_events; unreadable_events }, tail)
;;

let lookup_event_heat ~now table memory_id =
  let retrieved_count, last_retrieved_at =
    match Hashtbl.find_opt table.by_memory_id memory_id with
    | None -> 0, None
    | Some (count, last) -> count, Some last
  in
  let heat = Diff_query.classify_retrieval_heat ~now ~retrieved_count ~last_retrieved_at in
  { retrieved_count; last_retrieved_at; heat }
;;

type heat_tally =
  { hot : int
  ; warm : int
  ; cold : int
  ; never : int
  }

let empty_heat_tally = { hot = 0; warm = 0; cold = 0; never = 0 }

let count_heat ~now table tally memory_id =
  match (lookup_event_heat ~now table memory_id).heat with
  | Diff_query.Heat_hot -> { tally with hot = tally.hot + 1 }
  | Diff_query.Heat_warm -> { tally with warm = tally.warm + 1 }
  | Diff_query.Heat_cold -> { tally with cold = tally.cold + 1 }
  | Diff_query.Heat_never -> { tally with never = tally.never + 1 }
;;

let complete_heat_json ~total_events tally =
  `Assoc
    [ "status", `String "complete"
    ; "hot", `Int tally.hot
    ; "warm", `Int tally.warm
    ; "cold", `Int tally.cold
    ; "never_retrieved", `Int tally.never
    ; "total_events", `Int total_events
    ; "unreadable_event_lines", `Int 0
    ]
;;

let incomplete_heat_json
    ~inventory_unavailable ~failed_event_sources ~failed_snapshots ~unreadable_event_lines =
  `Assoc
    [ "status", `String "incomplete"
    ; "inventory_unavailable", `Bool inventory_unavailable
    ; "failed_event_sources", `Int failed_event_sources
    ; "failed_snapshots", `Int failed_snapshots
    ; "unreadable_event_lines", `Int unreadable_event_lines
    ]
;;

type event_heat =
  | Complete_events of event_heat_table
  | Unreadable_rows of int
  | Unavailable_event_source

let event_heat_of_read = function
  | Ok ({ unreadable_events = 0; _ } as table) -> Complete_events table
  | Ok { unreadable_events; _ } -> Unreadable_rows unreadable_events
  | Error _ -> Unavailable_event_source
;;

let fact_diff_entry_fields ~heat_lookup (fact : Types.fact) =
  let id = Types.memory_id fact in
  let retrieval_fields =
    match heat_lookup id with
    | Some hs ->
      [ "retrieval_count", `Int hs.retrieved_count
      ; "last_retrieved_at_unix", Json_encode.float_opt hs.last_retrieved_at
      ; "heat", `String (Diff_query.retrieval_heat_to_string hs.heat)
      ]
    | None ->
      [ "retrieval_count", `Null; "last_retrieved_at_unix", `Null; "heat", `Null ]
  in
  [ "memory_id", `String id
    ; "category", `String (Types.category_to_string fact.category)
    ; "origin", `String (Types.origin_kind_to_string fact.origin.kind)
    ; "text", `String fact.claim
    ; "first_seen_unix", `Float fact.first_seen
    ; "last_seen_unix", `Float fact.last_seen
    ] @ retrieval_fields
;;

let keeper_diff_json ~now ~config ~keeper_id ~range =
  let module Diff = Librarian_history_diff in
  let binding = Keeper_memory_writers.binding ~base_path:config.Workspace.base_path in
  let keepers_dir = binding.keepers_dir in
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  match Cur.read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id with
  | Error detail -> error_result Env.Store_unavailable ("snapshot read failed: " ^ detail)
  | Ok captured ->
    let snapshot = Option.map fst captured in
    let current = Option.fold ~none:[] ~some:(fun (s : Cur.t) -> s.facts) snapshot in
    let revision = Option.fold ~none:0 ~some:(fun (s : Cur.t) -> s.revision) snapshot in
    let filter, window, lo_time, hi_time, from_rev =
      match range with
      | Diff_query.Range_window w ->
        let lo = now -. Diff_query.window_seconds w in
        Diff.Time (lo, now), Some (Diff_query.window_to_string w), Some lo, Some now, None
      | Diff_query.Range_revs { from_rev; to_rev } ->
        Diff.Revisions (from_rev, Option.value ~default:max_int to_rev), None, None, None, Some from_rev in
    let max_bytes = Keeper_memory_os_render.hard_backstop_bytes
        ~maximum_bytes:(Env_config.KeeperMemoryOs.facts_max_bytes ()) in
    match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let open Result.Syntax in
      let* history, formation = Librarian_history_window.read_with_formation
          ~current:snapshot ~range:filter ~max_bytes log_path in
      let diff = Diff.project_window ~range:filter ~current ~revision history in
      let captured = Option.map (fun (s, digest) -> s, (digest () : Agent_core.Checkpoint_objects.digest :> string)) captured in
      let end_total = Memory_diff_projection.keeper_balance ~snapshot:captured
          ~range:filter ~history ~diff ~formation in
      Ok (history, diff, end_total)) with
    | Error error -> error_result Env.Store_unavailable
                       ("memory history read failed: " ^ Private_jsonl_scan.error_to_string error)
    | Ok (history, diff, end_total) ->
      let to_rev = match range with
        | Diff_query.Range_window _ -> None
        | Diff_query.Range_revs { to_rev = Some rev; _ } -> Some rev
        | Diff_query.Range_revs { to_rev = None; _ } -> Some (List.fold_left (fun hi (c : Librarian_memory_change.t) ->
            max hi c.revision) revision history.changes) in
      let visible = Hashtbl.create 64 in
      let remember fact = Hashtbl.replace visible (Types.memory_id fact) () in
      List.iter remember current;
      List.iter (function
        | _, Diff.Added f -> remember f
        | _, Updated { before; after; _ } -> remember before; remember after
        | _, (Removed _ | Successor_unavailable _) -> ()) diff.events;
      let heat =
        read_event_heat_table ~wanted:(Hashtbl.mem visible) ~keepers_dir ~keeper_id ()
        |> Result.map fst
        |> event_heat_of_read
      in
      let heat_lookup id =
        match heat with
        | Complete_events table -> Some (lookup_event_heat ~now table id)
        | Unreadable_rows _ | Unavailable_event_source -> None
      in
      let fact_fields = fact_diff_entry_fields ~heat_lookup in
      let int_opt = Json_encode.int_opt in
      let relation = function
        | Diff.Revision -> "revision" | Program_revision -> "program_revision"
        | Program_absorption -> "program_absorption" in
      let added = ref [] and updated = ref [] and retracted = ref [] and invalidated = ref [] and unresolved = ref [] in
      let rows_left = ref Librarian_archive.max_detailed_rows and bytes_left = ref max_bytes in
      let output_rows = ref diff.events_limited and output_bytes = ref false in
      let admit rows =
        let count = List.length rows in
        if count > !rows_left then (output_rows := true; false)
        else
          let bytes = List.fold_left (fun n (_, row) -> n + String.length (Yojson.Safe.to_string row) + 1) 0 rows in
          if bytes > !bytes_left then (output_bytes := true; false)
          else (bytes_left := !bytes_left - bytes; rows_left := !rows_left - count; true) in
      let ordered = List.mapi (fun order event -> order, event) diff.events in
      List.iter (fun (order, ((p : Diff.position), event)) ->
        let group = ref [] in
        let push target fields =
          group := (target, `Assoc (("order", `Int order) :: ("seq", int_opt p.seq) ::
                             ("at_unix", `Float p.at) :: fields)) :: !group
        in
        (match event with
        | Diff.Added f ->
          push added (("added_at_rev", int_opt p.revision) :: fact_fields f)
        | Updated { before; after; relation = r; body_source } ->
          let provenance = match body_source with
            | Diff.Same_commit -> "same_commit" | Held_before -> "held_before"
            | Current_snapshot -> "current_snapshot" | Archived_fact -> "archived_fact" in
          push updated [ "relation", `String (relation r); "at_rev", int_opt p.revision
                       ; "before", `Assoc (fact_fields before); "after", `Assoc (fact_fields after); "after_source", `String provenance ]
        | Successor_unavailable { before; successor_id; relation = r } ->
          push unresolved [ "before_id", `String (Types.memory_id before); "after_id", `String successor_id
                          ; "relation", `String (relation r); "at_rev", int_opt p.revision ]
        | Removed { fact; reason; missing } ->
          push retracted [ "memory_id", `String (Types.memory_id fact); "category", `String (Types.category_to_string fact.category)
                         ; "text", `String fact.claim; "removed_at_rev", int_opt p.revision
                         ; "removed_by", Json_encode.string_opt (Option.map (fun (s : Cur.source) -> Cur.source_kind_to_string s.kind) p.source)
                         ; "drop_reason", Json_encode.string_opt reason ];
          Option.iter (fun ids ->
            push invalidated [ "memory_id", `String (Types.memory_id fact); "text", `String fact.claim
                             ; "at_rev", int_opt p.revision; "missing_premise_ids", `List (List.map (fun s -> `String s) ids) ]) missing);
        if admit !group then List.iter (fun (target, row) -> target := row :: !target) !group)
        (List.rev ordered);
      let ticks = List.fold_left (fun ticks (c : Librarian_memory_change.t) ->
          let invalidated = List.fold_left (fun n (_, what) ->
            match what with Librarian_effects.Support_lost _ -> n + 1
            | Dropped _ | Molted _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ -> n) 0 c.removed in
          let row = `Assoc [ "seq", `Int c.seq; "rev", `Int c.revision; "at_unix", `Float c.at
                 ; "source", `String (Cur.source_kind_to_string c.source.kind)
                 ; "added", `Int (List.length c.added); "removed", `Int (List.length c.removed)
                 ; "invalidated", `Int invalidated ] in
          if admit [(), row] then row :: ticks else ticks) [] (List.rev diff.ticks) in
      let retrieval_heat =
        match heat with
        | Complete_events table ->
          List.fold_left
            (fun tally fact -> count_heat ~now table tally (Types.memory_id fact))
            empty_heat_tally current
          |> complete_heat_json ~total_events:table.total_events
        | Unreadable_rows unreadable_event_lines ->
          incomplete_heat_json ~inventory_unavailable:false ~failed_event_sources:0
            ~failed_snapshots:0 ~unreadable_event_lines
        | Unavailable_event_source ->
          incomplete_heat_json ~inventory_unavailable:false ~failed_event_sources:1
            ~failed_snapshots:0 ~unreadable_event_lines:0
      in
      let first_rev = function [] -> None | (c : Librarian_memory_change.t) :: _ -> Some c.revision in
      let count rows = `Int (List.length !rows) and body rows = `List !rows in
      let unplaced =
        match filter, history.changes with
        | Diff.Time _, _ -> 0
        | Revisions (lo, _), _ when Option.fold ~none:false
            ~some:(fun (f : Librarian_archive.folded) -> lo > f.max_revision) history.folded -> 0
        | Revisions (lo, _), (first : Librarian_memory_change.t) :: _ when lo > first.revision -> 0
        | Revisions _, _ -> history.unsequenced_count in
      let beyond_snapshot = match range with
        | Diff_query.Range_revs { to_rev = Some upper; _ } -> upper > revision
        | Diff_query.Range_revs { to_rev = None; _ } | Diff_query.Range_window _ -> false in
      let retention_applies = Option.fold ~none:false ~some:(Librarian_history_window.intersects filter) history.folded in
      let retention = match history.folded with None -> `Null | Some f ->
        `Assoc ["through_seq", `Int f.through_seq; "min_revision", `Int f.min_revision;
                "max_revision", `Int f.max_revision; "min_at", `Float f.min_at; "max_at", `Float f.max_at] in
      let partial = history.input_limited || !output_rows || !output_bytes || retention_applies || history.conflicting > 0 || history.unreadable > 0 || diff.gaps <> [] || diff.snapshot_ahead || diff.snapshot_behind
                    || unplaced > 0 || diff.unsequenced_in_range > 0 || !unresolved <> [] in
      Ok (Env.ok ~now
        (`Assoc
           [ "scope", `Assoc [ "kind", `String "keeper"; "keeper", `String keeper_id ]
           ; "range", `Assoc [ "window", Json_encode.string_opt window
                             ; "end_total", int_opt (if partial || beyond_snapshot then None else end_total)
                             ; "from_rev", int_opt (match from_rev with Some _ -> from_rev | None -> first_rev diff.ticks)
                             ; "to_rev", int_opt (match to_rev with Some _ -> to_rev | None -> first_rev (List.rev diff.ticks))
                             ; "from_unix", Json_encode.float_opt lo_time; "to_unix", Json_encode.float_opt hi_time ]
           ; "coverage", `Assoc [ "status", `String (if partial then "partial" else "complete")
                                ; "folded_detail", retention; "retention_applies", `Bool retention_applies
                                ; "input_limited", `Bool history.input_limited; "output_limited", `Bool (!output_rows || !output_bytes)
                                ; "limit_causes", `List (List.filter_map (fun (hit, name) ->
                                  if hit then Some (`String name) else None)
                                  [ history.live_cut.by_rows, "live_rows"; history.live_cut.by_bytes, "live_bytes";
                                    history.archive_cut.by_rows, "archive_rows"; history.archive_cut.by_bytes, "archive_bytes";
                                    !output_rows, "result_rows"; !output_bytes, "result_bytes" ])
                                ; "row_limit", `Int Librarian_archive.max_detailed_rows; "byte_limit", `Int max_bytes
                                ; "conflicting_sequences", `Int history.conflicting
                                ; "unsequenced_in_window", `Int diff.unsequenced_in_range
                                ; "unplaced_in_revision_range", `Int unplaced
                                ; "missing_sequences", `List (List.map (fun (g : Diff.gap) ->
                                      `Assoc [ "first", `Int g.first_seq; "last", `Int g.last_seq ]) diff.gaps)
                                ; "snapshot_ahead", `Bool diff.snapshot_ahead; "snapshot_behind", `Bool diff.snapshot_behind
                                ; "unreadable_lines", `Int history.unreadable
                                ; "unresolved_successors", count unresolved ]
           ; "counts", `Assoc [ "total_facts_now", `Int (List.length current); "added", count added; "updated", count updated
                              ; "retracted", count retracted; "invalidated", count invalidated
                              ; "journal_failures_in_window", `Int 0; "journal_quarantines_in_window", `Int 0
                              ; "undecodable_journal_lines", `Int (Librarian_history_window.undecodable_rows history) ]
           ; "retrieval_heat", retrieval_heat
           ; "revisions", `List ticks; "added", body added; "updated", body updated; "retracted", body retracted
           ; "invalidated", body invalidated; "unresolved_links", body unresolved
           ; ( "writer_status"
             , Keeper_memory_writer_health.(
                 keeper_writer ~config binding keeper_id |> keeper_writer_to_json) ) ]))
;;

(* Reuse the shared warm-read File_version_cache from Memory_diff_projection so
   REST /api/v1/memory/diff and GraphQL Query.memoryDiff share decoded heat tables. *)
let fleet_retrieval_heat_json ~now ~keepers_dir =
  Memory_diff_projection.fleet_retrieval_heat ~now ~keepers_dir
  |> Memory_diff_projection.retrieval_heat_summary_to_json
;;

let world_diff_json_from_mvcc_db ~now ~reads_keeper ~base_path ~keepers_dir ~range =
  let module Store = World_memory_store in
  let reads_fact = World_memory_types.fact_readable ~reads_keeper in
  match Store.read_balance_snapshot ~reads_fact ~base_path with
  | Error err ->
    error_result
      Env.Store_unavailable
      ("world memory history unavailable: " ^ Store.error_to_string err)
  | Ok {inventory = snapshot; changes; observed_rev = max_seq; verified} ->
    let retained_from_seq = match changes with
      | [] -> None
      | (first, _) :: _ -> Some first.World_memory_types.seq in
    let from_unix_opt, to_unix_opt, from_rev_opt, to_rev_opt, window_label, filter =
      match range with
      | Diff_query.Range_window window ->
        let from_unix = now -. Diff_query.window_seconds window in
        ( Some from_unix, Some now, None, None, Some (Diff_query.window_to_string window)
        , Librarian_history_window.Time (from_unix, now) )
      | Diff_query.Range_revs { from_rev; to_rev } ->
        let upper = Option.value to_rev ~default:max_seq in
        ( None, None, Some from_rev, Some upper, None
        , Librarian_history_window.Revisions (from_rev, upper) )
    in
    let in_range (event : World_memory_types.change_event) =
      Librarian_history_window.includes filter ~at:event.recorded_at ~revision:(Some event.seq)
    in
    let active_public_count, end_total =
      Memory_diff_projection.world_balance_counts ~reads_fact ~snapshot ~verified ~head:max_seq
        ~range:filter changes
    in
    let undated = ref 0 in
    let added = ref [] in
    let updated = ref [] in
    let retracted = ref [] in
    let revisions = ref [] in
    let edges = ref 0 in
    let index_updates = ref 0 in
    let digest_commits = ref 0 in
    let missing_evidence = ref 0 in
    let module Diff_op = struct
      type t =
        | Added
        | Updated
        | Retracted
        | Edge_added
        | Index_upserted
        | Digest_committed

      let to_string = function
        | Added -> "added"
        | Updated -> "updated"
        | Retracted -> "retracted"
        | Edge_added -> "edge_added"
        | Index_upserted -> "index_upserted"
        | Digest_committed -> "digest_committed"
    end in
    let emit_revision ?replacement (event : World_memory_types.change_event) ~(op : Diff_op.t) =
      if Option.is_none (Ptime.of_float_s event.recorded_at) then incr undated;
      let fields =
        [ "rev", `Int event.seq
        ; "batch_id", `String (World_memory_types.change_event_kind_to_string event.kind)
        ; "fact_id", `String event.target_id
        ; "recorded_at", `String (rfc3339_of_unix event.recorded_at)
        ; "op", `String (Diff_op.to_string op)
        ]
      in
      let fields =
        match replacement with
        | None -> fields
        | Some ({ predecessor_fact_id; predecessor_claim; successor_fact_id; successor_claim }
                 : Store.public_replacement) ->
          let endpoint fact_id claim = `Assoc [ "fact_id", `String fact_id; "claim", `String claim ] in
          ( "replacement"
          , `Assoc
              [ "predecessor", endpoint predecessor_fact_id predecessor_claim
              ; "successor", endpoint successor_fact_id successor_claim
              ] )
          :: fields
      in
      revisions := `Assoc fields :: !revisions
    in
    let emit_fact destination (event : World_memory_types.change_event)
          ~(current : World_memory_types.fact_version) ~previous ~(op : Diff_op.t) =
      let version_text (version : World_memory_types.fact_version) = version.version_text in
      let before_text = Option.map version_text previous |> Json_encode.string_opt in
      let payload = World_memory_types.change_event_to_json event in
      let fact_fields =
        [ "seq", `Int event.seq
        ; "fact_id", `String event.target_id
        ; "summary", `String event.summary
        ; "recorded_at", `String (rfc3339_of_unix event.recorded_at)
        ; "claim_id", `String event.target_id
        ; "claim_text", `String current.version_text
        ; "before_text", before_text
        ; "author_keeper", `String event.actor
        ; "ts", (if Float.is_finite event.recorded_at then `Float event.recorded_at else `Null)
        ]
      in
      let values =
        match op with
        | Diff_op.Updated ->
          [ "before", before_text; "after", payload ]
        | Diff_op.Added
        | Diff_op.Retracted
        | Diff_op.Edge_added
        | Diff_op.Index_upserted
        | Diff_op.Digest_committed ->
          [ "batch_id", `String (World_memory_types.change_event_kind_to_string event.kind)
          ; "payload", payload ]
      in
      destination := `Assoc (fact_fields @ values) :: !destination;
      emit_revision event ~op
    in
    changes
    |> List.iter (fun (event, kind) ->
      if in_range event then match kind with
      | Store.Claim_added current -> emit_fact added event ~current ~previous:None ~op:Diff_op.Added
      | Store.Claim_updated { previous; current } ->
        emit_fact updated event ~current ~previous ~op:Diff_op.Updated
      | Store.Claim_retracted { previous; current } ->
        emit_fact retracted event ~current ~previous ~op:Diff_op.Retracted
      | Store.Shared_edge replacement -> incr edges; emit_revision ?replacement event ~op:Diff_op.Edge_added
      | Store.Shared_index -> incr index_updates; emit_revision event ~op:Diff_op.Index_upserted
      | Store.Shared_digest -> incr digest_commits; emit_revision event ~op:Diff_op.Digest_committed
      | Store.Private_change -> ()
      | Store.Missing_change_evidence -> incr missing_evidence);
    let data =
      `Assoc
        [ "source", `String "world_memory_db"
        ; "scope", `Assoc [ "kind", `String "world" ]
        ; "observed_rev", `Int max_seq
        ; ( "range"
          , `Assoc
              [ "window", Json_encode.string_opt window_label
              ; "end_total", Json_encode.int_opt end_total
              ; "from_rev", Json_encode.int_opt from_rev_opt
              ; "to_rev", `Int (Option.value to_rev_opt ~default:max_seq)
              ; "from_unix", Json_encode.float_opt from_unix_opt
              ; "to_unix", Json_encode.float_opt to_unix_opt
              ] )
        ; ( "counts"
          , `Assoc
              [ "total_claims_now", `Int active_public_count
              ; "added", `Int (List.length !added)
              ; "updated", `Int (List.length !updated)
              ; "retracted", `Int (List.length !retracted)
              ; "incomplete_batches", `Int 0
              ; "aborted_batches", `Int 0
              ] )
        ; ( "history"
          , `Assoc
              [ "edge_changes", `Int !edges
              ; "index_updates", `Int !index_updates
              ; "digest_commits", `Int !digest_commits
              ; "missing_evidence", `Int !missing_evidence
              ; "retained_from_seq", Json_encode.int_opt retained_from_seq
              ] )
        ; "retrieval_heat", fleet_retrieval_heat_json ~now ~keepers_dir
        ; "revisions", `List (List.rev !revisions)
        ; "added", `List (List.rev !added)
        ; "updated", `List (List.rev !updated)
        ; "retracted", `List (List.rev !retracted)
        ; "unparseable_timestamps", `Int !undated
        ]
    in
    Ok (Env.ok ~now data)
;;

let world_diff_json ~now ~reads_keeper ~config ~range =
  let base_path = config.Workspace.base_path in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path).keepers_dir in
  (* An absent database reads as an empty history, so it answers the same
     shape with no revisions. *)
  match World_memory_store.presence ~base_path with
  | Present | Absent ->
    world_diff_json_from_mvcc_db ~now ~reads_keeper ~base_path ~keepers_dir ~range
  | Unreadable detail ->
    error_result
      Env.Store_unavailable
      ("world memory db unavailable: "
       ^ World_memory_store.error_to_string (Db_unavailable detail))
;;

let diff_json ?(now = Time_compat.now ()) ~reads_keeper ~config ~scope ~range () =
  match scope with
  | Diff_query.Scope_world -> world_diff_json ~now ~reads_keeper ~config ~range
  | Diff_query.Scope_keeper keeper_id -> keeper_diff_json ~now ~config ~keeper_id ~range
;;

let respond_result ~req reqd = function
  | Ok json -> Http.Response.json_value ~compress:true ~request:req json reqd
  | Error (status, json) ->
    Http.Response.json_value ~status ~compress:true ~request:req json reqd
;;

let add_routes router =
  router
  |> Server_route.get
       (Server_route.Permission Masc_domain.CanReadState)
       "/api/v1/memory/diff"
       (fun state req reqd ->
          let config = Mcp_server.workspace_config state in
          (* Asked here, because the pool job runs off the request's fiber. *)
          let reads_keeper =
            match Server_auth_context.current () with
            | None -> fun (_ : string) -> false
            | Some { Server_auth_context.caller; state } ->
              fun keeper -> Server_auth_context.can_read_keeper_private ~state caller ~keeper
          in
          let parsed =
            Diff_query.parse_diff_query
              ~scope:(Server_utils.query_param req "scope")
              ~keeper:(Server_utils.query_param req "keeper")
              ~window:(Server_utils.query_param req "window")
              ~from_rev:(Server_utils.query_param req "from_rev")
              ~to_rev:(Server_utils.query_param req "to_rev")
          in
          match parsed with
          | Error (field, msg) ->
            respond_result ~req reqd (error_result ~field Env.Invalid_param msg)
          | Ok ((Diff_query.Scope_keeper keeper as scope), range) ->
            Server_auth_gate_wrappers.with_keeper_access
              reqd
              ~scope:Server_auth_context.Private_read
              ~keeper
              (fun () ->
                 let result =
                   Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                     diff_json ~reads_keeper ~config ~scope ~range ())
                 in
                 respond_result ~req reqd result)
          | Ok ((Diff_query.Scope_world as scope), range) ->
            let result =
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                diff_json ~reads_keeper ~config ~scope ~range ())
            in
            respond_result ~req reqd result)
;;
