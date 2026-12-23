open Result.Syntax

module By_id = Set_util.StringMap

(* ========================================================================= *)
(* 3. Query.keeperMemoryFacts (/api/v1/keepers/:k/memory-facts)              *)
(* ========================================================================= *)

type search_turn_occurrence =
  { sto_turn_ref : Ids.Turn_ref.t
  ; sto_recorded_at : float
  ; sto_count : int
  }

type search_history_records =
  { shr_by_fact : search_turn_occurrence By_id.t By_id.t
  ; shr_unreadable : int
  ; shr_unlinked : int
  }

type search_history_raw =
  | Sh_absent
  | Sh_unavailable
  | Sh_read of
      { sh_records : search_history_records
      ; sh_from_start : bool
      ; sh_partial_tail : bool
      }

type search_history_status =
  | Shs_available
  | Shs_partial
  | Shs_absent
  | Shs_unavailable

type search_history_coverage =
  { shc_source : string
  ; shc_scope : string
  ; shc_status : search_history_status
  ; shc_unreadable_rows : int
  ; shc_unlinked_searches : int
  }

let empty_search_records =
  { shr_by_fact = By_id.empty; shr_unreadable = 0; shr_unlinked = 0 }

let add_search_occurrence ~turn_ref ~recorded_at by_fact memory_id =
  let add turns =
    By_id.update (Ids.Turn_ref.to_string turn_ref)
      (function
        | None ->
            Some
              { sto_turn_ref = turn_ref
              ; sto_recorded_at = recorded_at
              ; sto_count = 1
              }
        | Some prior ->
            Some
              { sto_turn_ref = turn_ref
              ; sto_recorded_at = Float.max recorded_at prior.sto_recorded_at
              ; sto_count = prior.sto_count + 1
              })
      turns
  in
  By_id.update memory_id
    (fun previous -> Some (add (Option.value previous ~default:By_id.empty)))
    by_fact

let ordinary_ids_of_json values =
  let rec loop acc = function
    | [] -> Some (List.sort_uniq String.compare acc)
    | `String id :: rest when Keeper_memory_os_types.is_ordinary_memory_id id ->
        loop (id :: acc) rest
    | ( `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _
      | `Assoc _ )
      :: _ ->
        None
  in
  loop [] values

let add_search_record ~keeper records fields =
  let bad = { records with shr_unreadable = records.shr_unreadable + 1 } in
  let keys = List.map fst fields in
  let timestamp =
    match List.assoc_opt "ts_unix" fields with
    | Some (`Float at) when Float.is_finite at && at >= 0. -> Some at
    | Some (`Int at) when at >= 0 -> Some (float_of_int at)
    | Some
        ( `Float _ | `Int _ | `Null | `Bool _ | `Intlit _ | `String _ | `List _
        | `Assoc _ )
    | None ->
        None
  in
  let owner_matches =
    match List.assoc_opt "keeper_name" fields with
    | None -> true
    | Some (`String owner) -> String.equal keeper owner
    | Some
        (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
      ->
        false
  in
  if
    (not owner_matches)
    || List.length (List.sort_uniq String.compare keys) <> List.length keys
  then bad
  else
    match (List.assoc_opt "matched_memory_ids" fields, timestamp) with
    | Some (`List raw_ids), Some recorded_at -> (
        match (ordinary_ids_of_json raw_ids, List.assoc_opt "turn_ref" fields) with
        | None, _ -> bad
        | Some [], _ -> records
        | Some (_ :: _), (Some `Null | None) ->
            { records with shr_unlinked = records.shr_unlinked + 1 }
        | Some ids, Some (`String raw) -> (
            match Ids.Turn_ref.of_string raw with
            | Some turn_ref
              when Ids.Turn_ref.absolute_turn turn_ref >= 0
                   && String.equal (Ids.Turn_ref.to_string turn_ref) raw ->
                { records with
                  shr_by_fact =
                    List.fold_left
                      (add_search_occurrence ~turn_ref ~recorded_at)
                      records.shr_by_fact ids
                }
            | Some _ | None -> bad)
        | ( Some (_ :: _)
          , Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
          ) ->
            bad)
    | ( ( Some
            ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
            | `Assoc _ )
        | None )
      , _ )
    | Some (`List _), None ->
        bad

let add_search_line ~keeper records line =
  match Yojson.Safe.from_string line with
  | `Assoc fields -> (
      match List.assoc_opt "event" fields with
      | Some (`String "memory_search") -> add_search_record ~keeper records fields
      | Some
          ( `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
          | `List _ | `Assoc _ )
      | None ->
          records)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _
  | exception Yojson.Json_error _ ->
      { records with shr_unreadable = records.shr_unreadable + 1 }

(* Matches [masc.dashboard]'s [decision_tail_max_bytes] (500 KiB) without
   depending on the downstream [masc.dashboard] library. *)
let decision_tail_max_bytes = 500_000

let read_search_history_inline ~config ~keeper =
  let path = Keeper_types_support.keeper_decision_log_path config keeper in
  match
    Keeper_memory_recall.read_tail_of_file path
      ~max_bytes:decision_tail_max_bytes
      ~max_lines:max_int
  with
  | Error cause ->
      Keeper_memory_recall.record_memory_recall_read_error
        ~site:"memory_search_turns" path cause;
      Sh_unavailable
  | Ok Keeper_memory_recall.No_file -> Sh_absent
  | Ok (Keeper_memory_recall.Tail tail) ->
      let lines, partial_tail =
        match (tail.completion, List.rev tail.lines) with
        | Keeper_memory_recall.Partial_last_line, _unfinished :: complete ->
            (List.rev complete, true)
        | Keeper_memory_recall.Partial_last_line, [] ->
            ([], not tail.from_file_start)
        | Keeper_memory_recall.Complete, _ -> (tail.lines, false)
      in
      Sh_read
        { sh_records =
            List.fold_left (add_search_line ~keeper) empty_search_records lines
        ; sh_from_start = tail.from_file_start
        ; sh_partial_tail = partial_tail
        }

let search_turns_for history ~memory_id =
  let turns =
    match history with
    | Sh_absent | Sh_unavailable -> []
    | Sh_read { sh_records; _ } -> (
        match By_id.find_opt memory_id sh_records.shr_by_fact with
        | None -> []
        | Some rows -> List.map snd (By_id.bindings rows))
  in
  let latest_first a b = Float.compare b.sto_recorded_at a.sto_recorded_at in
  List.stable_sort latest_first turns

let search_history_coverage_of history =
  let shc_status, shc_unreadable_rows, shc_unlinked_searches =
    match history with
    | Sh_absent -> (Shs_absent, 0, 0)
    | Sh_unavailable -> (Shs_unavailable, 0, 0)
    | Sh_read { sh_records; sh_from_start; sh_partial_tail } ->
        let partial =
          (not sh_from_start) || sh_partial_tail
          || sh_records.shr_unreadable > 0
          || sh_records.shr_unlinked > 0
        in
        ( (if partial then Shs_partial else Shs_available)
        , sh_records.shr_unreadable
        , sh_records.shr_unlinked )
  in
  { shc_source = "keeper_memory_search"
  ; shc_scope = "current_decision_log"
  ; shc_status
  ; shc_unreadable_rows
  ; shc_unlinked_searches
  }

type memory_fact_events_view =
  { mfe_search_turns : search_turn_occurrence list
  ; mfe_summary : Keeper_memory_os_events.summary
  }

type memory_ordinary_fact_view =
  { mof_memory_id : string
  ; mof_fact : Keeper_memory_os_types.fact
  ; mof_merged_from : string list
  ; mof_events : memory_fact_events_view
  }

type memory_ordinary_present_view =
  { mop_revision : int
  ; mop_snapshot_sha256 : string
  ; mop_updated_at : float
  ; mop_facts : memory_ordinary_fact_view list
  ; mop_support_invalidations : Keeper_memory_os_current.support_invalidation list
  }

type memory_ordinary_branch =
  | Mob_absent
  | Mob_present of memory_ordinary_present_view
  | Mob_read_error of string

type memory_source_bound_branch =
  | Msb_absent
  | Msb_present of Keeper_memory_source_current.t
  | Msb_read_error of string

type memory_facts_view =
  { mf_keeper : string
  ; mf_dashboard_surface : string
  ; mf_ordinary : memory_ordinary_branch
  ; mf_source_bound : memory_source_bound_branch
  ; mf_search_history : search_history_coverage
  ; mf_events_unreadable_lines : int
  ; mf_events_read_error : string option
  }

let memory_os_keepers_dir (config : Workspace.config) =
  (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir

let read_commit_lineage_inline ~keepers_dir ~keeper_id =
  let log_path =
    Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id
  in
  let collect (revisions, merges) (fact, removal) =
    match (removal : Librarian_effects.removal) with
    | (Revised_into into_id | Superseded_by into_id)
      when Keeper_memory_os_types.is_ordinary fact ->
        ( { Keeper_memory_os_types.superseded =
              Keeper_memory_os_types.memory_id fact
          ; superseded_by = into_id
          }
          :: revisions
        , merges )
    | Merged_into into_id when Keeper_memory_os_types.is_ordinary fact ->
        ( revisions
        , { Keeper_memory_os_types.absorbed =
              Keeper_memory_os_types.memory_id fact
          ; into = into_id
          }
          :: merges )
    | Revised_into _ | Superseded_by _ | Merged_into _ | Retracted _ | Dropped _
    | Support_lost _ | Molted _ ->
        (revisions, merges)
  in
  Librarian_archive.history log_path
  |> Result.map (fun history ->
         let { Librarian_archive.active = history; counts; coverage } =
           Librarian_archive.lineage history
         in
         let old =
           List.fold_left
             (fun acc (entry : Librarian_archive.left) ->
               collect acc (entry.fact, entry.removal))
             ([], []) history.Librarian_archive.unsequenced
         in
         let revisions, merges =
           List.fold_left
             (fun acc (c : Librarian_memory_change.t) ->
               List.fold_left collect acc c.removed)
             old history.changes
         in
         let detail =
           match coverage with
           | Librarian_observation_laws.Counts.Live_only ->
               let damage =
                 if history.unreadable = 0 then ""
                 else
                   Printf.sprintf
                     "%d unreadable or conflicting memory history records. "
                     history.unreadable
               in
               Some
                 (damage
                  ^ "Only events from the active journal generation were \
                     counted. Retraction counts are lower bounds.")
           | Librarian_observation_laws.Counts.Lower_bound
             when history.unreadable > 0 ->
               Some
                 (Printf.sprintf
                    "%d unreadable or conflicting memory history records; \
                     retraction counts are lower bounds"
                    history.unreadable)
           | Librarian_observation_laws.Counts.Lower_bound
             when Librarian_archive.missing_folded_counters history ->
               Some "older history was folded without complete retraction counts"
           | Librarian_observation_laws.Counts.Lower_bound ->
               Some
                 "Memory journal coverage is incomplete. Retraction counts are \
                  lower bounds."
           | Librarian_observation_laws.Counts.Complete -> None
         in
         (List.rev revisions, List.rev merges, counts, detail))
  |> Result.map_error Private_jsonl_scan.error_to_string

let read_keeper_memory_facts_inline ~(config : Workspace.config) ~keeper :
    memory_facts_view =
  let keepers_dir = memory_os_keepers_dir config in
  let event_rows, sidecar_read_error =
    match Keeper_memory_os_events.read ~keepers_dir ~keeper_id:keeper with
    | Ok rows -> (rows, None)
    | Error error ->
        ([], Some (Keeper_memory_os_events.file_read_error_to_string error))
  in
  let revisions, merges, counts, lineage_read_error =
    match read_commit_lineage_inline ~keepers_dir ~keeper_id:keeper with
    | Ok result -> result
    | Error detail ->
        ( []
        , []
        , Memory_id_clset.empty
        , Some ("memory commit log lineage read failed: " ^ detail) )
  in
  let merged_from_index : (string, string list) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (link : Keeper_memory_os_types.absorbed_statement) ->
      if not (String.equal link.absorbed link.into) then
        let prev =
          Option.value ~default:[]
            (Hashtbl.find_opt merged_from_index link.into)
        in
        Hashtbl.replace merged_from_index link.into (link.absorbed :: prev))
    merges;
  let merged_from_for memory_id =
    Option.value ~default:[] (Hashtbl.find_opt merged_from_index memory_id)
    |> List.sort_uniq String.compare
  in
  let events_read_error =
    match (sidecar_read_error, lineage_read_error) with
    | None, None -> None
    | Some detail, None | None, Some detail -> Some detail
    | Some sidecar, Some journal -> Some (sidecar ^ "; " ^ journal)
  in
  let events =
    List.filter_map
      (fun (_, row) -> match row with Ok event -> Some event | Error _ -> None)
      event_rows
  in
  let events_unreadable_lines =
    List.length
      (List.filter
         (fun (_, row) -> match row with Ok _ -> false | Error _ -> true)
         event_rows)
  in
  let search_history = read_search_history_inline ~config ~keeper in
  let ordinary =
    match
      Keeper_memory_os_current.read_with_snapshot_sha256 ~keepers_dir
        ~keeper_id:keeper
    with
    | Error detail -> Mob_read_error detail
    | Ok None -> Mob_absent
    | Ok (Some (snapshot, snapshot_sha256)) ->
        let facts =
          match snapshot.Keeper_memory_os_current.facts with
          | [] -> []
          | raw_facts ->
              let pairs =
                List.map
                  (fun fact -> (Keeper_memory_os_types.memory_id fact, fact))
                  raw_facts
              in
              let summaries =
                Keeper_memory_os_events.summaries_for
                  ~memory_ids:(List.map fst pairs) ~revisions
                  ~retracted_count:(fun id ->
                    (Memory_id_clset.find counts id).retracted)
                  events
              in
              List.map2
                (fun (memory_id, fact) summary ->
                  { mof_memory_id = memory_id
                  ; mof_fact = fact
                  ; mof_merged_from = merged_from_for memory_id
                  ; mof_events =
                      { mfe_search_turns =
                          search_turns_for search_history ~memory_id
                      ; mfe_summary = summary
                      }
                  })
                pairs summaries
        in
        Mob_present
          { mop_revision = snapshot.Keeper_memory_os_current.revision
          ; mop_snapshot_sha256 = snapshot_sha256
          ; mop_updated_at = snapshot.Keeper_memory_os_current.updated_at
          ; mop_facts = facts
          ; mop_support_invalidations = snapshot.change.invalidated
          }
  in
  let source_bound =
    match
      Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir
        ~keeper_id:keeper
    with
    | Error detail -> Msb_read_error detail
    | Ok None -> Msb_absent
    | Ok (Some snapshot) -> Msb_present snapshot
  in
  { mf_keeper = keeper
  ; mf_dashboard_surface = "/api/v1/keepers/:name/memory-facts"
  ; mf_ordinary = ordinary
  ; mf_source_bound = source_bound
  ; mf_search_history = search_history_coverage_of search_history
  ; mf_events_unreadable_lines = events_unreadable_lines
  ; mf_events_read_error = events_read_error
  }

(* ========================================================================= *)
(* 4. Query.keeperMemoryJournal (/api/v1/keepers/:k/memory-journal)          *)
(* ========================================================================= *)

type journal_dropped_fact =
  { jdf_memory_id : string
  ; jdf_reason : string
  }

type journal_committed_entry =
  { jce_structural_id : string
  ; jce_recorded_at : float
  ; jce_revision : int
  ; jce_source : Keeper_memory_os_current.source
  ; jce_change : Keeper_memory_os_current.change
  ; jce_dropped : journal_dropped_fact list
  }

type journal_undecodable_entry =
  { jue_structural_id : string
  ; jue_error : string
  }

type journal_entry_view =
  | Je_committed of journal_committed_entry
  | Je_undecodable of journal_undecodable_entry

type journal_snapshot_view =
  { jsv_keeper : string
  ; jsv_dashboard_surface : string
  ; jsv_returned : int
  ; jsv_undecodable_lines : int
  ; jsv_entries : journal_entry_view list
  ; jsv_activity : Keeper_memory_activity.t option
  }

type journal_read_error_view =
  { jre_keeper : string
  ; jre_read_error : string
  }

type journal_result_view =
  | Jr_snapshot of journal_snapshot_view
  | Jr_read_error of journal_read_error_view

let undecodable_log_line_to_string = function
  | Librarian_log_store.Not_json -> "commit log line is not valid JSON"
  | Librarian_log_store.Inconsistent fault ->
      Librarian_log_store.inconsistency_to_string fault
  | Librarian_log_store.Malformed err ->
      Keeper_memory_os_types.wire_error_to_string err

let journal_projection_identity ~keeper_id line_offset =
  Printf.sprintf "memory:journal:%d:%s:%d" (String.length keeper_id) keeper_id
    line_offset

let read_memory_journal_entries_inline ~keepers_dir ~keeper_id ~limit =
  let* anchored = Keeper_memory_journal_outcome.recent_inline ~keepers_dir ~keeper_id ~limit in
  Ok
    (List.map
       (fun (line_offset, row) ->
         let structural_id =
           journal_projection_identity ~keeper_id line_offset
         in
         match row with
         | Error err ->
             Je_undecodable
               { jue_structural_id = structural_id
               ; jue_error = undecodable_log_line_to_string err
               }
         | Ok ((commit : Librarian_log.commit), retained) ->
             let source = Librarian_log.memory_source commit.cause in
             let invalidated =
               List.filter_map
                 (fun ((fact : Keeper_memory_os_types.fact), removal) ->
                   match (removal, fact.basis) with
                   | ( Librarian_effects.Support_lost { missing }
                     , Keeper_memory_os_types.Derived _ ) ->
                       let ids =
                         List.filter Keeper_memory_os_types.is_memory_id
                           missing
                         |> List.sort_uniq String.compare
                       in
                       if ids = [] then None
                       else
                         Some
                           { Keeper_memory_os_current.fact
                           ; missing_premise_ids = ids
                           }
                   | ( Librarian_effects.Support_lost _
                     , Keeper_memory_os_types.Observed _ )
                   | ( ( Librarian_effects.Dropped _
                       | Librarian_effects.Merged_into _
                       | Librarian_effects.Revised_into _
                       | Librarian_effects.Superseded_by _
                       | Librarian_effects.Retracted _
                       | Librarian_effects.Molted _ )
                     , Keeper_memory_os_types.(Observed _ | Derived _) )
                     ->
                       None)
                 commit.effects.removed
             in
             let dropped =
               List.filter_map
                 (fun ((fact : Keeper_memory_os_types.fact), removal) ->
                   match removal with
                   | Librarian_effects.Dropped { reason }
                   | Librarian_effects.Retracted { reason; _ }
                   | Librarian_effects.Molted { reason } ->
                       if String.equal (String.trim reason) "" then None
                       else
                         Some
                           { jdf_memory_id =
                               Keeper_memory_os_types.memory_id fact
                           ; jdf_reason = reason
                           }
                   | Librarian_effects.Merged_into _
                   | Librarian_effects.Revised_into _
                   | Librarian_effects.Superseded_by _
                   | Librarian_effects.Support_lost _ ->
                       None)
                 commit.effects.removed
             in
             let change : Keeper_memory_os_current.change =
               { added = commit.effects.added
               ; removed = List.map fst commit.effects.removed
               ; retained
               ; invalidated
               }
             in
             Je_committed
               { jce_structural_id = structural_id
               ; jce_recorded_at = commit.at
               ; jce_revision = commit.revision
               ; jce_source = source
               ; jce_change = change
               ; jce_dropped = dropped
               })
       anchored)

let read_keeper_memory_journal ~(config : Workspace.config) ~keeper ~limit
    ~include_activity : journal_result_view =
  let limit = Option.value ~default:50 limit |> max 1 |> min 500 in
  let keepers_dir = memory_os_keepers_dir config in
  let entries_res =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_logs_and_keeper_memory.keeperMemoryJournal" (fun () ->
        read_memory_journal_entries_inline ~keepers_dir ~keeper_id:keeper ~limit)
  in
  match entries_res with
  | Error detail ->
      Jr_read_error { jre_keeper = keeper; jre_read_error = detail }
  | Ok entries ->
      let undecodable =
        List.length
          (List.filter
             (function
               | Je_undecodable _ -> true
               | Je_committed _ -> false)
             entries)
      in
      (* [Keeper_memory_activity.read] offloads via [Executor_pool_ref] itself;
         call it after the journal projection finishes rather than nesting. *)
      let activity =
        if include_activity then
          Some (Keeper_memory_activity.read ~keepers_dir ~keeper_id:keeper ~limit)
        else None
      in
      Jr_snapshot
        { jsv_keeper = keeper
        ; jsv_dashboard_surface = "/api/v1/keepers/:name/memory-journal"
        ; jsv_returned = List.length entries
        ; jsv_undecodable_lines = undecodable
        ; jsv_entries = entries
        ; jsv_activity = activity
        }

(* ========================================================================= *)
(* 5. Query.keeperMemoryOsInternals (/api/v1/keepers/:k/memory-os-internals) *)
(* ========================================================================= *)

type compaction_stats_view =
  { cs_present : bool
  ; cs_epoch_count : int
  ; cs_archived_turns_count : int
  ; cs_anchor_bytes : int
  ; cs_latest_epoch_id : int option
  ; cs_covers_through_turn : string option
  ; cs_archived_epochs_through : int option
  ; cs_observations_count : int
  ; cs_read_error : string option
  }

type canonical_turns_stats_view =
  { cts_present : bool
  ; cts_turn_count : int
  ; cts_latest_turn_id : string option
  ; cts_latest_runtime_kind : string option
  ; cts_latest_runtime_id : string option
  ; cts_latest_created_at : float option
  ; cts_compaction_watermark_seq : int option
  ; cts_compaction_watermark_epoch : int option
  ; cts_history_resets_count : int
  ; cts_latest_reset_at : float option
  ; cts_read_error : string option
  }

type librarian_molt_view =
  { lm_writer_kind : string
  ; lm_writer_state : string option
  ; lm_pending_molt_json : string option
  ; lm_pending_molt_categories : string list
  ; lm_available_acts : string list
  }

type memory_os_internals_view =
  { moi_keeper : string
  ; moi_dashboard_surface : string
  ; moi_compaction : compaction_stats_view
  ; moi_canonical_turns : canonical_turns_stats_view
  ; moi_memory_digest : Keeper_memory_digest.cached_meta
  ; moi_librarian_molt : librarian_molt_view
  }

let string_list_of_json_field key fields =
  match List.assoc_opt key fields with
  | Some (`List items) ->
      List.filter_map
        (function
          | `String s -> Some s
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _
            ->
              None)
        items
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None ->
      []

let extract_librarian_molt writer_row : librarian_molt_view =
  let empty kind =
    { lm_writer_kind = kind
    ; lm_writer_state = None
    ; lm_pending_molt_json = None
    ; lm_pending_molt_categories = []
    ; lm_available_acts = []
    }
  in
  match writer_row with
  | `Assoc fields -> (
      match (List.assoc_opt "kind" fields, List.assoc_opt "row" fields) with
      | Some (`String "writer"), Some (`Assoc row_fields) ->
          let writer_state =
            match List.assoc_opt "state" row_fields with
            | Some (`String s) -> Some s
            | Some
                ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _
                | `Assoc _ )
            | None ->
                None
          in
          let pending_molt_json =
            match List.assoc_opt "pending_molt" row_fields with
            | None | Some `Null -> None
            | Some v -> Some (Yojson.Safe.to_string v)
          in
          { lm_writer_kind = "writer"
          ; lm_writer_state = writer_state
          ; lm_pending_molt_json = pending_molt_json
          ; lm_pending_molt_categories =
              string_list_of_json_field "pending_molt_categories" row_fields
          ; lm_available_acts =
              string_list_of_json_field "available_acts" row_fields
          }
      | Some (`String kind), _ -> empty kind
      | ( ( Some
              ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _
              | `Assoc _ )
          | None )
        , _ ) ->
          empty "unknown")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      empty "unknown"

let read_keeper_memory_os_internals ~(config : Workspace.config) ~keeper :
    memory_os_internals_view =
  let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
  let config_keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let compaction =
    match
      Keeper_compaction.inspect_stats ~keepers_dir:config_keepers_dir
        ~keeper_id:keeper
    with
    | Error err ->
        { cs_present = false
        ; cs_epoch_count = 0
        ; cs_archived_turns_count = 0
        ; cs_anchor_bytes = 0
        ; cs_latest_epoch_id = None
        ; cs_covers_through_turn = None
        ; cs_archived_epochs_through = None
        ; cs_observations_count = 0
        ; cs_read_error = Some (Keeper_compaction.store_error_to_string err)
        }
    | Ok s ->
        let latest_epoch_id, covers_through_turn, archived_epochs_through, obs =
          match s.latest_anchor with
          | None -> (None, None, None, 0)
          | Some a ->
              ( Some a.epoch_id
              , Some (Keeper_compaction_atom.coverage_to_string a.coverage)
              , a.archived_epochs_through
              , List.length a.observations )
        in
        { cs_present = s.present
        ; cs_epoch_count = s.epoch_count
        ; cs_archived_turns_count = s.archived_atom_count
        ; cs_anchor_bytes = s.anchor_bytes
        ; cs_latest_epoch_id = latest_epoch_id
        ; cs_covers_through_turn = covers_through_turn
        ; cs_archived_epochs_through = archived_epochs_through
        ; cs_observations_count = obs
        ; cs_read_error = None
        }
  in
  let canonical_turns =
    match
      Keeper_canonical_turn_store.inspect_stats ~keepers_dir:config_keepers_dir
        ~keeper_id:keeper
    with
    | Error err ->
        { cts_present = false
        ; cts_turn_count = 0
        ; cts_latest_turn_id = None
        ; cts_latest_runtime_kind = None
        ; cts_latest_runtime_id = None
        ; cts_latest_created_at = None
        ; cts_compaction_watermark_seq = None
        ; cts_compaction_watermark_epoch = None
        ; cts_history_resets_count = 0
        ; cts_latest_reset_at = None
        ; cts_read_error =
            Some (Keeper_canonical_turn_store.store_error_to_string err)
        }
    | Ok s ->
        { cts_present = s.present
        ; cts_turn_count = s.turn_count
        ; cts_latest_turn_id = Option.map Ids.Turn_id.to_string s.latest_turn_id
        ; cts_latest_runtime_kind =
            Option.map Keeper_canonical_turn_store.runtime_kind_to_string
              s.latest_runtime_kind
        ; cts_latest_runtime_id = s.latest_runtime_id
        ; cts_latest_created_at = s.latest_created_at
        ; cts_compaction_watermark_seq =
            Option.map Int64.to_int s.compaction_watermark_seq
        ; cts_compaction_watermark_epoch = s.compaction_watermark_epoch
        ; cts_history_resets_count = s.history_resets_count
        ; cts_latest_reset_at = s.latest_reset_at
        ; cts_read_error = None
        }
  in
  let memory_digest =
    Keeper_memory_digest.read_cached_meta ~keepers_dir:binding.keepers_dir
      ~keeper_id:keeper
  in
  let writer_row =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_logs_and_keeper_memory.keeperMemoryOsInternals.writer"
      (fun () ->
        Keeper_memory_writer_health.keeper_rows_for_binding ~config binding
          keeper)
  in
  { moi_keeper = keeper
  ; moi_dashboard_surface = "/api/v1/keepers/:name/memory-os-internals"
  ; moi_compaction = compaction
  ; moi_canonical_turns = canonical_turns
  ; moi_memory_digest = memory_digest
  ; moi_librarian_molt = extract_librarian_molt writer_row
  }
