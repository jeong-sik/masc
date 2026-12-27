module Inventory = Keeper_checkpoint_inventory

let json_of_file_stat = function
  | None -> `Null
  | Some ({ size_bytes; mtime } : Inventory.file_stat) ->
    `Assoc [ "size_bytes", `Int size_bytes; "mtime", `Float mtime ]
;;

let stat_json_of_path (path : string) =
  json_of_file_stat (Inventory.file_stat_of_path path)
;;

let is_current_source = function
  | Inventory.Agent_core_current -> true
  | Inventory.Agent_core_history -> false
;;

let agent_core_checkpoint_summary_json (summary : Inventory.summary) =
  `Assoc
    [ "snapshot_id", `String summary.snapshot_id
    ; "source_kind", `String (Inventory.source_kind_to_string summary.source_kind)
    ; "is_current", `Bool (is_current_source summary.source_kind)
    ; "status", `String (Inventory.status_to_string Inventory.Available)
    ; "path", `String summary.path
    ; "created_at", `Float summary.created_at
    ; "message_count", `Int summary.message_count
    ; "system_prompt_present", `Bool summary.system_prompt_present
    ; "latest_preview", Json_encode.string_opt summary.latest_preview
    ; "file_stat", json_of_file_stat summary.file_stat
    ]
;;

(* A superseded checkpoint carries both versions as numbers; every other
   failure carries the text [Inventory.error_detail] gives. *)
let checkpoint_load_error_detail_json
      (error : Keeper_checkpoint_store.checkpoint_load_error)
  =
  match error with
  | Keeper_checkpoint_store.Superseded_version { expected; got } ->
    `Assoc [ "expected", `Int expected; "found", `Int got ]
  | Not_found
  | Store_error _
  | Parse_error _
  | Newer_version _
  | Io_error _
  | Read_failed _
  | Agent_core_error _
  | Objects_invalid _ -> Json_encode.string_opt (Inventory.error_detail error)
;;

(* The fields, not the object: callers that splice this into a larger row need
   the association list, and taking it back apart from a [Yojson.Safe.t] forced
   them to handle a shape this function cannot produce. *)
let checkpoint_load_error_fields
      (error : Keeper_checkpoint_store.checkpoint_load_error)
  : (string * Yojson.Safe.t) list
  =
  [ "status", `String (Inventory.status_to_string (Inventory.status_of_error error))
  ; ( "error_kind"
    , `String (Inventory.error_kind_to_string (Inventory.error_kind error)) )
  ; "error_detail", checkpoint_load_error_detail_json error
  ]
;;

let checkpoint_load_error_json
      (error : Keeper_checkpoint_store.checkpoint_load_error)
  =
  `Assoc (checkpoint_load_error_fields error)
;;

let current_checkpoint_error_json
      (error : Keeper_checkpoint_store.checkpoint_load_error)
  =
  let kind = `String (Inventory.error_kind_to_string (Inventory.error_kind error)) in
  match error with
  | Keeper_checkpoint_store.Not_found -> `Null
  | Superseded_version { expected; got } ->
    `Assoc [ "kind", kind; "expected", `Int expected; "found", `Int got ]
  | Store_error _
  | Parse_error _
  | Newer_version _
  | Io_error _
  | Read_failed _
  | Agent_core_error _
  | Objects_invalid _ ->
    `Assoc [ "kind", kind; "detail", Json_encode.string_opt (Inventory.error_detail error) ]
;;

let checkpoint_load_failure_json (failure : Inventory.unreadable) =
  let identity_fields =
    [ "snapshot_id", `String failure.snapshot_id
    ; ( "source_kind"
      , `String (Inventory.source_kind_to_string Inventory.Agent_core_history) )
    ; "is_current", `Bool false
    ; "path", `String failure.path
    ; "file_stat", json_of_file_stat failure.file_stat
    ]
  in
  `Assoc (identity_fields @ checkpoint_load_error_fields failure.error)
;;

let inventory_json (config : Workspace.config) (name : string)
  : [ `OK | `Not_found ] * Yojson.Safe.t
  =
  match Inventory.read config name with
  | Error (Inventory.Meta_unreadable message) ->
    `Not_found, `Assoc [ "error", `String message ]
  | Error Inventory.Keeper_not_found ->
    ( `Not_found
    , `Assoc [ "error", `String (Printf.sprintf "keeper %S not found" name) ] )
  | Ok inventory ->
    let current_json, current_error =
      match inventory.current with
      | Inventory.Current_available summary ->
        agent_core_checkpoint_summary_json summary, `Null
      | Current_unavailable error -> `Null, current_checkpoint_error_json error
    in
    ( `OK
    , `Assoc
        [ "keeper", `String name
        ; "trace_id", `String (Keeper_id.Trace_id.to_string inventory.trace_id)
        ; "session_dir", `String inventory.session_dir
        ; "current", current_json
        ; ( "current_status"
          , `String
              (Inventory.status_to_string (Inventory.current_status inventory.current)) )
        ; "current_error", current_error
        ; ( "input_wait_observation"
          , Keeper_input_wait_observation.to_json
              (Keeper_input_wait_observation.read
                 ~base_path:config.base_path
                 ~keeper_name:inventory.keeper_name
                 ~expected_trace:inventory.trace_id) )
        ; "history", `List (List.map agent_core_checkpoint_summary_json inventory.history)
        ; ( "history_errors"
          , `List (List.map checkpoint_load_failure_json inventory.history_errors) )
        ]
    )
;;

type purge_report =
  { messages_before : int
  ; messages_after : int
  ; bytes_before : int
  ; bytes_after : int
  ; reasoning_blocks_stripped : int
  ; tool_results_cleared : int
  ; messages_dropped_at_structural_break : int
  }

type purge_target = Current | Reviewed of Agent_core_sha256.t
type purge_request = Preview | Apply of purge_target

type purge_result =
  { keeper : string
  ; trace_id : string
  ; apply_allowed : bool
  ; applied : bool
  ; preview_id : Agent_core_sha256.t option
  ; history_count : int
  ; backup_path : string option
  ; report : purge_report
  ; warnings : string list
  }

type purge_error =
  | Purge_invalid_keeper_name of string
  | Purge_keeper_not_found of string
  | Purge_keeper_active of string
  | Purge_checkpoint_unavailable of string
  | Purge_checkpoint_invalid of string
  | Purge_turn_log_unreadable of string
  | Purge_librarian_cancel_failed of string
  | Purge_backup_failed of string
  | Purge_source_changed
  | Purge_install_failed of string
  | Purge_turn_log_not_written of string

let purge_error_to_string = function
  | Purge_invalid_keeper_name keeper ->
    Printf.sprintf "invalid keeper name: %s" keeper
  | Purge_keeper_not_found keeper ->
    Printf.sprintf "keeper %S not found" keeper
  | Purge_keeper_active keeper ->
    Printf.sprintf
      "keeper %S is still registered; shut it down completely before applying checkpoint purge"
      keeper
  | Purge_checkpoint_unavailable detail ->
    "checkpoint unavailable: " ^ detail
  | Purge_checkpoint_invalid detail ->
    "checkpoint purge refused: " ^ detail
  | Purge_turn_log_unreadable detail ->
    "checkpoint purge refused: turn log unreadable: " ^ detail
  | Purge_librarian_cancel_failed detail ->
    "checkpoint purge refused: Librarian lane could not be stopped: " ^ detail
  | Purge_backup_failed detail ->
    "checkpoint backup failed: " ^ detail
  | Purge_source_changed ->
    "checkpoint or cleanup plan changed; preview the current checkpoint again"
  | Purge_install_failed detail ->
    "checkpoint purge install failed: " ^ detail
  | Purge_turn_log_not_written detail ->
    "nothing was purged; the Keeper's turn log line was not written: " ^ detail
;;

let checkpoint_ref_load_error_to_string =
  Keeper_checkpoint_store.checkpoint_ref_load_error_to_string
;;

let purge_report_json report =
  `Assoc
    [ "messages_before", `Int report.messages_before
    ; "messages_after", `Int report.messages_after
    ; "bytes_before", `Int report.bytes_before
    ; "bytes_after", `Int report.bytes_after
    ; "bytes_removed", `Int (report.bytes_before - report.bytes_after)
    ; "reasoning_blocks_stripped", `Int report.reasoning_blocks_stripped
    ; "tool_results_cleared", `Int report.tool_results_cleared
    ; ( "messages_dropped_at_structural_break"
      , `Int report.messages_dropped_at_structural_break )
    ]
;;

let purge_schema = "masc.keeper_checkpoint_purge.v1"

let purge_result_json ~request result =
  let action =
    match request with
    | Preview -> "preview_purge"
    | Apply Current -> "apply_purge"
    | Apply (Reviewed _) -> "apply_previewed_purge"
  in
  `Assoc
    [ "schema", `String purge_schema
    ; "ok", `Bool true
    ; "action", `String action
    ; "keeper", `String result.keeper
    ; "trace_id", `String result.trace_id
    ; "apply_allowed", `Bool result.apply_allowed
    ; "applied", `Bool result.applied
    ; "preview_id", Json_encode.string_opt (Option.map Agent_core_sha256.to_hex result.preview_id)
    ; "history_count", `Int result.history_count
    ; "backup_path", Json_encode.string_opt result.backup_path
    ; "report", purge_report_json result.report
    ; "warnings", Json_encode.string_list result.warnings
    ]
;;

(* One backup per source checkpoint: the head and the objects it names, as
   the session holds them, so a retried purge of the same source reuses it
   and copying it over the session dir puts the checkpoint back. *)
let workspace_owner_root ~config =
  Filename.dirname (Workspace.masc_dir config)
;;

let backup_root_for_workspace ~config =
  Filename.concat
    (Filename.concat (workspace_owner_root ~config) "artifacts")
    "checkpoint-purge-backups"
;;

let backup_dir_for_source ~config ~trace_id (source_ref : Keeper_checkpoint_ref.t) =
  Filename.concat
    (backup_root_for_workspace ~config)
    (Printf.sprintf "backups-checkpoint-purge-%s-%s" trace_id
       (Agent_core_sha256.to_hex source_ref.sha256))
;;

type purge_computed =
  { source_ref : Keeper_checkpoint_ref.t
  ; purged : Agent_core.Checkpoint.t
  ; history : Keeper_checkpoint_store.purge_history
  ; preview_id : Agent_core_sha256.t
  ; raw_report : Keeper_checkpoint_purge.report
  ; report : purge_report
  }

type purge_plan =
  | Purge_unchanged of purge_report
  | Purge_install of purge_computed

(* Closing an open turn changes the physical head but keeps its content
   reference. The turn log can also change the result without moving that
   reference. Bind both sides and the archive not covered by the backup. *)
let purge_preview_id config ~keeper_name (source : Keeper_checkpoint_ref.t)
    ~after ~report (history : Keeper_checkpoint_store.purge_history) =
  let module Hash = Agent_core_sha256 in
  Yojson.Safe.to_string
    (`List
       [ `String purge_schema
       ; `String (Workspace.masc_dir config)
       ; `String keeper_name
       ; `String (Keeper_id.Trace_id.to_string source.trace_id)
       ; `Int source.turn_count
       ; `String (Hash.to_hex source.sha256)
       ; `String (Hash.to_hex after)
       ; purge_report_json report
       ; `String (Hash.to_hex history.archive_digest)
       ])
  |> Hash.digest_string
;;

let turn_log_place config ~keeper_name ~trace_id ~session_dir : Keeper_turn_log_recorder.place =
  { keepers_dir = Workspace.keepers_runtime_dir config
  ; base_path = config.Workspace.base_path
  ; keeper_name
  ; session_dir
  ; session_id = trace_id
  }
;;

(* Reads what the purge reads and computes the purged checkpoint. Nothing is
   written. *)
let purge_compute config ~keeper_name ~trace_id ~session_dir =
  (match
     ( Keeper_checkpoint_store.load_agent_core_exact_snapshot
         ~session_dir
         ~session_id:trace_id
     , Keeper_turn_log_recorder.named
         (turn_log_place config ~keeper_name ~trace_id ~session_dir) )
   with
   | Error error, _ ->
     Error
       (Purge_checkpoint_unavailable
          (checkpoint_ref_load_error_to_string error))
   | Ok _, Error not_read ->
     Error
       (Purge_turn_log_unreadable
          (Keeper_turn_log_recorder.not_recorded_to_string not_read))
   | Ok snapshot, Ok named ->
     let source_ref = Keeper_checkpoint_store.exact_snapshot_reference snapshot in
     let source = Keeper_checkpoint_store.exact_snapshot_checkpoint snapshot in
     (* The report measures the whole checkpoint in the value codec's
        JSON; the backup copies the head and its objects. *)
     let purge_result =
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         let checkpoint =
           { source with Agent_core.Checkpoint.context = Agent_core.Context.copy source.context }
         in
         match Agent_core.Checkpoint.to_json_result checkpoint with
         | Error error ->
           Error
             (Purge_checkpoint_invalid
                (Agent_core.Error.to_string error))
         | Ok source_json ->
           let source_bytes = Yojson.Safe.to_string source_json in
           (match
              Keeper_checkpoint_purge.purge
                ~config:Keeper_checkpoint_purge.default_config
                ~named
                checkpoint
            with
            | Error error ->
              Error
                (Purge_checkpoint_invalid
                   (Keeper_checkpoint_purge.purge_error_to_string error))
            | Ok (purged, purge_report) ->
              let purged_bytes = Agent_core.Checkpoint.to_string purged in
              let after =
                if String.equal source_bytes purged_bytes then None
                else Some (Agent_core_sha256.digest_string purged_bytes)
              in
              Ok (purged, String.length source_bytes, String.length purged_bytes, purge_report, after)))
     in
     (match purge_result with
      | Error _ as error -> error
      | Ok (purged, bytes_before, bytes_after, raw_report, after) ->
        let report =
          { messages_before = raw_report.messages_before
          ; messages_after = raw_report.messages_after
          ; bytes_before
          ; bytes_after
          ; reasoning_blocks_stripped = raw_report.reasoning_blocks_stripped
          ; tool_results_cleared = raw_report.tool_results_cleared
          ; messages_dropped_at_structural_break =
              raw_report.messages_dropped_at_structural_break
          }
        in
        match after with
        | None -> Ok (Purge_unchanged report)
        | Some after ->
          (match Keeper_checkpoint_store.read_purge_history ~session_dir with
           | Error detail -> Error (Purge_checkpoint_unavailable detail)
           | Ok history ->
             let preview_id = purge_preview_id config ~keeper_name source_ref ~after ~report history in
             Ok (Purge_install { source_ref; purged; history; preview_id; raw_report; report }))))
;;

let purge_install config ~keeper_name ~trace_id ~session_dir
      { source_ref; purged; history; report; raw_report; _ }
  =
  let backup_dir = backup_dir_for_source ~config ~trace_id source_ref in
  (match
     Keeper_checkpoint_store.back_up_canonical
       ~session_dir
       ~session_id:trace_id
       ~ownership_root:(workspace_owner_root ~config)
       ~backup_dir
       ~content:source_ref.sha256
   with
   | Error (Keeper_checkpoint_store.Backup_content_changed _) ->
     Error Purge_source_changed
   | Error
       (( Keeper_checkpoint_store.Backup_canonical_unreadable _
        | Keeper_checkpoint_store.Backup_canonical_absent
        | Keeper_checkpoint_store.Backup_object_unreadable _
        | Keeper_checkpoint_store.Backup_file_conflict _
        | Keeper_checkpoint_store.Backup_write_failed _
        | Keeper_checkpoint_store.Backup_read_back_mismatch _ ) as failure) ->
     Error
       (Purge_backup_failed
          (Keeper_checkpoint_store.backup_error_to_string failure))
   | Ok (_ : Keeper_checkpoint_store.canonical_backup) ->
     let backup_path = backup_dir in
     (match
        Keeper_checkpoint_store.save_agent_core_if_source
          ~session_dir
          ~expected_source_ref:source_ref
          ~boundary:Agent_core.Checkpoint_objects.Turn_closes
          purged
      with
      | Keeper_checkpoint_store.Not_installed
          { cause = Source_changed _; _ } ->
        Error Purge_source_changed
      | Not_installed
          { cause =
              ( Keeper_checkpoint_store.Source_unavailable _
              | Keeper_checkpoint_store.Candidate_identity_invalid _
              | Keeper_checkpoint_store.Candidate_session_mismatch _
              | Keeper_checkpoint_store.Candidate_turn_regressed _
              | Keeper_checkpoint_store.Candidate_unencodable _
              | Keeper_checkpoint_store.Candidate_content_mismatch _
              | Keeper_checkpoint_store.Candidate_not_after_base _
              | Keeper_checkpoint_store.Objects_not_installed _
              | Keeper_checkpoint_store.Commit_not_installed _ ) as cause
          ; _
          } ->
        Error
          (Purge_install_failed
             (Keeper_checkpoint_store.checkpoint_cas_error_to_string cause))
      | Installed installed ->
        (* The archive entries are heads of the checkpoint
           before the purge; while one is there, the object
           sweep keeps what the purge removed. *)
        let history_warnings =
          match Keeper_checkpoint_store.delete_purge_history ~session_dir history with
          | Error detail -> [ "could not confirm history cleanup: " ^ detail ]
          | Ok { removed = _; left } ->
            List.map (fun entry -> "history archive entry kept: " ^ entry) left
        in
        Log.Keeper.info
          ~keeper_name
          "checkpoint purge applied trace=%s messages=%d->%d \
           bytes=%d->%d reasoning_blocks_stripped=%d \
           tool_results_cleared=%d \
           messages_dropped_at_structural_break=%d backup=%s"
          trace_id
          report.messages_before
          report.messages_after
          report.bytes_before
          report.bytes_after
          report.reasoning_blocks_stripped
          report.tool_results_cleared
          raw_report.messages_dropped_at_structural_break
          backup_path;
        Ok
          { keeper = keeper_name
          ; trace_id
          ; apply_allowed = true
          ; applied = true
          ; preview_id = None
          ; history_count = List.length history.snapshot_ids
          ; backup_path = Some backup_path
          ; report
          ; warnings =
              List.map
                Keeper_checkpoint_store
                .checkpoint_installation_auxiliary_to_string
                installed.auxiliary
              @ history_warnings
          }))
;;

let check_purge_target target plan =
  match target, plan with
  | Current, (Purge_unchanged _ | Purge_install _) -> Ok plan
  | Reviewed expected, Purge_install { preview_id; _ }
    when Agent_core_sha256.equal expected preview_id -> Ok plan
  | Reviewed _, (Purge_unchanged _ | Purge_install _) -> Error Purge_source_changed
;;

let purge_current_unlocked config ~keeper_name ~request =
  match Keeper_meta_store.read_meta_resolved config keeper_name with
  | Error detail -> Error (Purge_checkpoint_unavailable detail)
  | Ok None -> Error (Purge_keeper_not_found keeper_name)
  | Ok (Some (_, meta)) ->
    let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
    let session_dir = Keeper_types_support.keeper_session_dir config trace_id in
    let registered () =
      Keeper_registry.is_registered ~base_path:config.Workspace.base_path keeper_name
    in
    let compute () = purge_compute config ~keeper_name ~trace_id ~session_dir in
    let not_applied ~apply_allowed ~preview_id ~history_count report =
      { keeper = keeper_name
      ; trace_id
      ; apply_allowed
      ; applied = false
      ; preview_id
      ; history_count
      ; backup_path = None
      ; report
      ; warnings = []
      }
    in
    (match request with
     | Preview ->
       let stopped = not (registered ()) in
       Result.map
         (fun plan ->
            let apply_allowed = stopped && not (registered ()) in
            match plan with
            | Purge_unchanged report ->
              not_applied ~apply_allowed ~preview_id:None ~history_count:0 report
            | Purge_install { report; preview_id; history; _ } ->
              not_applied ~apply_allowed
                ~preview_id:(if apply_allowed then Some preview_id else None)
                ~history_count:(List.length history.snapshot_ids) report)
         (compute ())
     | Apply _ when registered () -> Error (Purge_keeper_active keeper_name)
     | Apply target ->
        let prepare () =
          Result.bind (compute ()) (check_purge_target target)
        in
        (* RFC librarian-call-only-proposes §5.2, §5.6: a purge that drops what
           follows a break shrinks the head, so the turn log line goes first
           and names what is dropped. The purged history is saved with every
           message closed. A purge that drops nothing rewrote only what the
           log has named and writes no line, and one that changes nothing
           installs nothing. *)
        let line : purge_plan -> Keeper_turn_log_reset.line = function
          | Purge_unchanged _ -> No_line
          | Purge_install { raw_report; _ } ->
            Keeper_checkpoint_purge.turn_log_line raw_report
        in
        let change = function
          | Purge_unchanged report ->
            Ok (not_applied ~apply_allowed:true ~preview_id:None ~history_count:0 report)
          | Purge_install computed ->
            purge_install config ~keeper_name ~trace_id ~session_dir computed
        in
        match
          Keeper_turn_log_reset.run ~at:(Time_compat.now ())
            ~new_log_id:(Keeper_turn_log.Log_id.fresh ())
            (turn_log_place config ~keeper_name ~trace_id ~session_dir)
            ~prepare ~line ~change
        with
        | Ok result -> result
        | Error (Path_refused error) -> Error error
        | Error ((Open_not_closed _ | Line_not_written _ | Line_not_planned) as refusal) ->
          Error
            (Purge_turn_log_not_written
               (Keeper_turn_log_reset.refusal_to_string purge_error_to_string refusal)))
;;

let purge_current config ~keeper_name ~request =
  let keeper_name = String.trim keeper_name in
  if not (Keeper_config.validate_name keeper_name)
  then Error (Purge_invalid_keeper_name keeper_name)
  else match request with
  | Preview -> purge_current_unlocked config ~keeper_name ~request
  | Apply _ ->
    Keeper_lifecycle_reservation.with_key_lock
      ~base_path:config.Workspace.base_path
      ~keeper_name
      (fun () ->
         if
           Keeper_registry.is_registered
             ~base_path:config.Workspace.base_path
             keeper_name
         then Error (Purge_keeper_active keeper_name)
         else
           (* The Librarian lane is server-owned and outlives this Keeper: a
              durable enqueue for the stopped Keeper still signals it, and the
              queue refresh prepares a working state from the checkpoint
              before it checks for an owner. A unit that read the old bytes
              and committed after the install would save a working state
              hashed against them. It would not fit the rewritten history
              ([Prefix_changed]), so every Agent-Core turn would start without
              it, from the Librarian's read position or its own turn start,
              until the Librarian wrote it again from atom 0. So new units are
              kept out, and running ones cancelled and awaited, for the whole
              read-rewrite-install. The purge also cancels the running
              catch-up, so the Librarian is resubmitted once the exclusion is
              released. *)
           match
             Eio_context.run_on_owner_domain (fun () ->
               Keeper_memory_lane.with_librarian_purge
                 ~base_path:config.Workspace.base_path
                 ~keeper_name
                 (fun () -> purge_current_unlocked config ~keeper_name ~request))
           with
           | Error error ->
             Error
               (Purge_librarian_cancel_failed
                  (Keeper_memory_lane.purge_cancel_error_to_string error))
           | Ok result -> result)
;;

let linked_artifact_json ~kind path =
  `Assoc
    [ "kind", `String kind
    ; "path", `String path
    ; "present", `Bool (Fs_compat.file_exists path)
    ; "file_stat", stat_json_of_path path
    ]
;;
