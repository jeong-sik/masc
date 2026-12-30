module M = Tool_blob_maintenance
module Board = Masc_board_handlers.Board_paths
module Inventory = Agent_core.Execution_journal_inventory

let tree name = M.Store { name; classification = M.In_scope M.Tree }

let execution_file ~root:_ ~path =
  let call_under parent directory =
    String.equal (Filename.basename (Filename.dirname directory)) parent
    && Result.is_ok (Keeper_id.Trace_id.of_string (Filename.basename directory))
  in
  let dir = Filename.dirname path in
  let name = Filename.basename path in
  if (String.equal name Inventory.wal_name || String.equal name Inventory.authority_name)
     && (call_under Keeper_fs.native_executions_dirname dir
         || (String.equal (Filename.basename dir) Keeper_fs.request_journal_dirname
             && call_under Keeper_fs.request_executions_dirname (Filename.dirname dir)))
  then M.Journal
      { wal_name = Inventory.wal_name
      ; authority_name = Inventory.authority_name
      ; fold = Inventory.fold
      }
  else M.Record
;;

let execution_tree name =
  M.Store
    { name
    ; classification = M.In_scope (M.Classified_tree
        { classify_file = execution_file; exclude_directory = (fun ~root:_ ~path:_ -> None) })
    }
;;

(* The queue owns single-digest receipts directly in a Keeper's directory.
   Its GitHub CLI owns a few configuration files one level below. Never feed
   credentials to the JSON parser, even for diagnostics. Other paths,
   including same-named files in session histories, retain the full scan. *)
let keeper_file ~root ~path =
  let owner directory =
    String.equal (Filename.dirname directory) root
    && Result.is_ok (Keeper_id.Keeper_name.of_string (Filename.basename directory))
  in
  let parent = Filename.dirname path in
  let keeper_dir = Filename.dirname parent in
  if owner parent && Keeper_queue_receipt_store.is_signature_filename (Filename.basename path)
  then M.Receipt Keeper_queue_receipt_store.is_signature_body
  else if owner keeper_dir && Keeper_github_identity.is_config_file ~keeper_dir ~path
  then M.Private_config
  else execution_file ~root ~path
;;

(* The old Muse launcher put its XDG home next to our own delivery stores.
   Current homes live in [official-clients/]. Neither home supplies MASC
   records. In particular, this must not hide the outbox or its receipts. *)
let keeper_directory ~root ~path =
  if Keeper_official_client_paths.is_legacy_muse_storage ~keepers_root:root ~path
  then Some M.Vendor_client_home
  else None
;;

let tree_with_blob_bodies name =
  M.Store { name; classification = M.In_scope M.Tree_with_blob_bodies }
let request_records name =
  M.Store { name; classification = M.In_scope M.Request_records }
let payload_tree name = M.Store { name; classification = M.In_scope M.Payload_tree }
let file name = M.Store { name; classification = M.In_scope M.File }
let excluded reason name = M.Store { name; classification = M.Excluded reason }
let no_reference = excluded M.Writes_no_reference
let attachment_only = excluded M.Attachment_references_only

let finder_metadata = excluded M.Finder_metadata M.finder_metadata_name

let unpublished_writes =
  M.Names { matches = Fs_compat.is_unpublished_write_name; reason = M.Unpublished_write }
;;

let dated_tree root =
  let is_day_file ~month ~file =
    match Dated_jsonl.Layout.year_and_month_of_directory_name month with
    | Some (year, month) -> Dated_jsonl.Layout.day_file_name_is_valid ~year ~month file
    | None -> false
  in
  let is_side_file = Dated_jsonl.Store.is_side_file (Dated_jsonl.Store.Root root) in
  M.Store
    { name = Dated_jsonl.Store.Root.relative_path root
    ; classification = M.In_scope (M.Dated_tree { is_day_file; is_side_file })
    }
;;

let dated_store root =
  let name = Dated_jsonl.Store.Root.relative_path root in
  let open Dated_jsonl.Store.Root in
  match root with
  (* Tool-call rows can be the only owner of a result. The bounded wire
     capture owns its references for as long as its row stays in retention. *)
  | Tool_calls | Wire_capture -> dated_tree root
  | Audit_approvals
  | Verdicts
  | Audit
  | Telemetry
  | Events
  | Agent_core_events
  | Costs
  | Provider_usage_history
  | Telemetry_coverage_gaps
  (* A passage line names records by id and digest. *)
  | Patchbay_passages -> no_reference name
  (* Rows carry observability previews truncated to 200 bytes
     ([Observability_redact.default_max_len]) and [_seq] is a plain counter;
     no reader resolves blobs from here, while authoritative stores
     ([tool_calls], [wire-capture], [board_posts.jsonl], [keepers]) stay in
     scope. *)
  | Activity_events -> excluded M.Truncated_copies name
;;

let lane_addons =
  M.Place
    { name = Lane_addon_store.name_in_masc_dir
    ; entries =
        [ (* Prepared evidence stays owned before its message commits. *)
          tree Lane_addon_store.broadcasts_directory
          (* Evidence retains original packet bytes as well as JSON input
             and model output. Scan embedded tool blob references without
             requiring arbitrary packet payloads to be JSON records. *)
        ; payload_tree "evidence"
        ; payload_tree "sampling-evidence"
        ; tree "host-results"
        ; tree "sampling"
        ; tree "sampling-outcomes"
        ; no_reference Lane_addon_store.actions_directory
        ; no_reference Lane_addon_store.bindings_directory
        ; tree Lane_addon_store.exact_requests_directory
        ; tree Lane_addon_store.tool_request_owners_directory
        ; tree Lane_addon_store.tool_request_bodies_directory
        ; no_reference Lane_addon_store.tool_request_removals_directory
        ; no_reference Lane_addon_store.observations_directory
        ; no_reference Lane_addon_store.preserved_directory
        ; no_reference Lane_addon_store.sequences_directory
        ; no_reference Lane_addon_asks.dirname
        ; no_reference Lane_addon_document_owner.dirname
        ; no_reference Lane_addon_native_claim.kept_files_dirname
        ; no_reference Lane_addon_native_claim.native_claims_directory
        ; no_reference Lane_addon_subscription.cursors_directory
        ; no_reference Lane_addon_worker_state.native_state_directory
        ; finder_metadata
        ; unpublished_writes
        ]
    }
;;

let workspace =
  List.map dated_store Dated_jsonl.Store.Root.all
  @ [ tree Keeper_gate_path.dirname
    ; M.Store
        { name = Common.keepers_runtime_dirname
        ; classification = M.In_scope (M.Classified_tree
            { classify_file = keeper_file; exclude_directory = keeper_directory })
        }
    ; tree Keeper_chat_store.chat_dirname
      (* The provenance index of each transcript: delivery keys, row ids and
         digests derived from the transcript, never a blob reference. *)
    ; no_reference Keeper_chat_store.chat_index_dirname
    ; tree Workspace_utils_paths_backend.messages_dirname
    ; execution_tree Workspace_init.traces_dirname
    ; tree Keeper_msg_async_store.requests_dirname
      (* Published reports own every revision, whatever chat or logs keep.
         Their bodies live in [Tool_blob_store] and may embed [Attachment_store]
         media, so attachment GC dereferences their live body blobs too. *)
    ; tree_with_blob_bodies Published_artifact_store.dirname
    ; file (Board.persisted_filename Board.Posts)
    ; file (Board.persisted_filename Board.Comments)
    ; lane_addons
    ; excluded M.Blob_store Tool_blob_store.dirname
    ; excluded M.Sweep_record Tool_blob_maintenance.dirname
    ; excluded M.Other_media_store Keeper_memory_postcard_store.dirname
    ; excluded M.Other_media_store Keeper_memory_postcard_store.scenes_dirname
    ; excluded M.Other_media_store Attachment_store.dirname
    ; excluded M.Truncated_copies (Common.keeper_runtime_store_dirname Common.Keeper_trajectories)
      (* Runtime diagnostic logs may carry formatted or truncated previews; no
         reader resolves blobs from logs/. *)
    ; excluded M.Truncated_copies Common.logs_dirname
    ; excluded M.Operator_config Config_dir_resolver.config_dirname
    ; excluded M.Repository_mirror Config_dir_resolver.repos_dirname
      (* Per-Keeper sandbox bundles and git clones; references inside are user
         or repository text, not MASC tool-blob ownership. *)
    ; excluded M.Repository_mirror Playground_paths.dirname
    ; finder_metadata
    ; unpublished_writes
    ; M.Names
        { matches = Runtime_antigravity_home.is_keeper_prepare_lock_name
        ; reason = M.Writes_no_reference
        }
    ; no_reference Workspace_utils_paths_backend.agents_dirname
    ; no_reference Workspace_utils_paths_backend.state_filename
    ; no_reference Workspace_utils_paths_backend.archive_filename
    ; attachment_only Workspace_utils_paths_backend.tasks_dirname
    ; no_reference Workspace_broadcast.mention_outbox_dirname
    ; no_reference Workspace_broadcast.mention_outbox_quarantine_dirname
    ; no_reference (Board.persisted_filename Board.Reactions)
    ; no_reference (Board.persisted_filename Board.Sub_boards)
    ; no_reference (Board.persisted_filename Board.Votes)
      (* Records only deletion decision ids and target post/comment/sub-board
         ids; its [.lock] sidecar matches via [derived]. *)
    ; no_reference (Board.persisted_filename Board.Deletion)
    ; no_reference Common.auth_dirname
      (* The folder of the persons of a multi-account installation holds their
         logins, keys, Keeper conversations and the homes of their official
         clients. None writes a reference. A person's turn gives its client no
         tool of masc (an empty strict --mcp-config,
         test_server_preview_keeper_turn), so no
         output of a masc tool is stored for it. The person MCP answers with
         the text of its routes. *)
    ; no_reference Runtime_account_home_layout.accounts_dir
      (* Operator and Keeper vendor CLI homes under [.masc/official-clients/]
         (codex, claude, antigravity) hold logins,
         caches, symlinks, and vendor logs that MASC never resolves blobs from.
         MASC's own official-client outbox and consumed tool results sit under
         [keepers/], which remains in scope. *)
    ; excluded M.Vendor_client_home Runtime_account_home_layout.clients_dir
    ; no_reference Common.searxng_dirname
    ; no_reference Common.tui_dirname
    ; no_reference Common.tui_music_dirname
    ; no_reference Common.tui_account_login_filename
    ; no_reference Common.tui_play_pending_filename
    ; no_reference Common.tui_artifact_share_pending_filename
    ; no_reference Config_dir_resolver.constitution_dirname
    ; no_reference Config_dir_resolver.locks_dirname
    ; no_reference Config_dir_resolver.credentials_dirname
    ; no_reference Config_dir_resolver.tmp_dirname
    ; attachment_only Config_dir_resolver.wiki_dirname
    ; no_reference Config_dir_resolver.microvm_dirname
    ; no_reference Config_dir_resolver.runtime_dirname
    ; no_reference Schedule_store.schedules_filename
    ; no_reference Schedule_store.finished_schedules_filename
    ; no_reference Schedule_store.schedule_notes_filename
    ; attachment_only Goal_store.goals_filename
    ; no_reference Goal_store.goal_events_filename
    ; no_reference Goal_measurement.filename
    ; no_reference Goal_verification.verifications_filename
    ; no_reference Goal_verification_run_registry.storage_filename
    ; no_reference Goal_criterion_review.filename
      (* A request record names the text bodies it stored whole by their
         content address. The sweep counts those references: a body no record
         names any more becomes a candidate. The record also carries the
         producer's text, which is not read as markers. *)
    ; request_records Workspace_verification_store.verifications_dirname
      (* Binary evidence bodies are files of the request directory. They
         reference no blob. *)
    ; no_reference Workspace_verification_store.evidence_body_directory
    ; no_reference Verification_run_registry.storage_filename
    ; no_reference Exact_lane_run_registry.storage_filename
      (* Exact-lane inputs embed Librarian working contexts, HITL tool inputs,
         and Board attention requests, which can carry tool blob references. *)
    ; payload_tree Exact_lane_run_registry.payload_dirname
      (* A row names its deliverable by content address only. The bundle goes
         to the checker box and is never put in the blob store: a submission
         is compared with it by packing its own snapshot again. *)
    ; no_reference Keeper_check_run_record.storage_filename
    ; attachment_only Artifact_draft_store.dirname
    ; no_reference Tool_misc_web_fetch.artifacts_dirname
    ; no_reference Voice_bridge_core.audio_dirname
    ; no_reference Voice_config.filename
    (* The voice session store was deleted; a workspace that ran it still has the
       directory, so the name stays a known writes-no-reference entry. *)
    ; no_reference "voice_sessions"
    ; no_reference Keeper_board_attention_candidate.dirname
    ; no_reference Keeper_board_attention_partition.dirname
    ; no_reference Keeper_connector_names.dirname
    ; no_reference Keeper_execute_output_files.capture_dirname
    ; no_reference Keeper_external_attention.dirname
    (* External_activity stores metadata and webhook event IDs, not blob handles. *)
    ; no_reference "external-activity.sqlite3"
    ; no_reference Lane_webhook_ingress_store.database_filename
    ; no_reference Keeper_fork_store.database_filename
    ; no_reference Keeper_isolated_walk.forks_dirname
      (* Operator-owned shared-folder declarations and S3 credentials. *)
    ; no_reference Keeper_storage.registry_dirname
      (* Tool results are joined by [execution_id], never inline blob handles;
         [Attachment_emitted] carries [att_<64hex>] references. *)
    ; attachment_only Keeper_chat_event_log.events_dirname
    ; attachment_only Keeper_chat_event_log.turn_events_dirname
    ; no_reference Keeper_input_marker.file_name
    ; no_reference Keeper_host_exchange.dirname
    ; no_reference Common.patchbay_dirname
    ; no_reference Server_tls_material.tls_dirname
    (* Completion-review execution checkpoints persist [History.Stored] media
       references pointing into outer [.masc/tool_blobs]. *)
    ; execution_tree Verifier_review_execution.dirname
    ; no_reference Web_push_file.dir_name
    ; no_reference Common.connectors_dirname
    ; no_reference Common.cache_dirname
    ; no_reference Keeper_identity_tools.identity_dirname
    ; no_reference Keeper_efficiency.cache_dirname
    ; no_reference Keeper_volume_repair.store_dirname
    ; no_reference Keeper_ask_store.dirname
    ; no_reference Keeper_microvm_shim_readiness.recovery_namespace
    ; no_reference Keeper_paused_work_disposition_receipt.store_dirname
    ; no_reference Keeper_secret_projection.secrets_dirname
    ; no_reference Install_secret_store.dirname
    ; no_reference Keeper_secret_redaction.ssh_dirname
    ; no_reference Candle_ledger.file_name
    ; no_reference Common.current_tasks_dirname
    ; no_reference Task.Planning_eio.trash_dirname
      (* Nothing writes this cache any more; a workspace from before still
         holds the file. *)
    ; no_reference "trajectory-summary-cache.json"
      (* Nor the line counts of the dated stores. *)
    ; no_reference "dated-jsonl-count-cache.json"
      (* Nor these copies of the tool-call rows. *)
    ; no_reference "tool_usage"
    ; no_reference "tool-events"
      (* Nor these records of Keeper state changes and decisions. *)
    ; no_reference "transition-audit"
    ; no_reference "decision_audit"
      (* Nor this log of what came due in the schedules. *)
    ; no_reference "schedules"
      (* Nor these copies of the queue rows that a removed route cancelled. *)
    ; no_reference "event-queue-bulk-backups"
    ; no_reference Server_mcp_transport_http_session.sessions_filename
    ; no_reference Host_fd_pressure_poller.state_filename
    ; no_reference Builtin_skill_package.skills_dirname
    ; no_reference Builtin_skill_package.state_dirname
    ; no_reference Common.dos_dirname
    ; no_reference Common.msx_dirname
    ; no_reference Fs_compat.Publication_recovery.directory_leaf
    ; no_reference Metrics_store_eio.metrics_dirname
    ; no_reference Operator_pending_confirm.operator_dirname
    ; no_reference Config_dir_resolver.packages_dirname
    ; no_reference Browser_goal_space.filename
    ; no_reference Play_room.dirname
    ; no_reference Prompt_preset.presets_dirname
    ; no_reference Prompt_preset.staging_dirname
    ; no_reference Prompt_override_persistence.filename
    ; no_reference Published_artifact_check_store.dirname
    ; no_reference Run_eio.runs_dirname
    ; no_reference Tool_metrics_store.database_filename
    ; no_reference World_memory_db.database_filename
    ; no_reference World_memory_review.dirname
    ; no_reference Workspace_memory_ledger.dirname
    ; no_reference Presentation_runtime_dependencies.runtime_tools_dirname
      (* A finished request keeps the tool's answer as it was given, so a
         reference in that answer lives as long as the record. *)
    ; tree Mcp_task_store.dirname
      (* A panel record holds the question, the answers as free text and what
         they cost. No type it is made of carries a reference. *)
    ; no_reference Panel_evidence_store.dirname
      (* A receipt keeps the digest of the reply it sent, not the reply. *)
    ; no_reference Server_discord_operator_reply.receipts_dirname
      (* A reading is named after its original's digest but does not own the
         original: Keeper_media_reading_maintenance removes the reading once
         no durable record holds the original. *)
    ; no_reference Keeper_media_reading.store_dirname
      (* Skill bodies from before an edit, like the skills themselves. *)
    ; no_reference Workspace_skill_update.history_dirname
      (* The digest of the last schema sent to Hive. *)
    ; no_reference Graphql_hive_publisher.dirname
    ; no_reference Managed_workspace_paths.preference_filename
      (* A server starts beside this file only when it holds no setting. *)
    ; no_reference Server_retired_settings_file.filename
      (* Copies a person saved from the TUI. *)
    ; no_reference Common.tui_exports_dirname
    ]
;;

let config_keepers =
  [ M.Keeper_files { suffix = Config_dir_resolver.keeper_toml_suffix; reason = M.Operator_config }
  ; M.Keeper_files { suffix = Keeper_vision_tool.vision_store_suffix; reason = M.Other_media_store }
    (* The Librarian working context keeps whole chat operations, media
       sources included. *)
  ; M.Decoded_keeper_files
      { suffix = Keeper_librarian_context.filename_suffix
      ; decode =
          (fun path ->
             Keeper_librarian_context.read_committed_file path
             |> Result.map (Option.map Keeper_librarian_context.snapshot_json))
      }
    (* The recall index names the published context. The current recall pin
       and the dated recall history own it, and recall publishes it again
       from the committed working context when it is gone. *)
  ; M.Keeper_files
      { suffix = Keeper_librarian_context_recall.filename_suffix
      ; reason = M.Repairable_pointer
      }
    (* The Memory OS stores in this directory carry claim text, timestamps,
       memory and trace ids, request ids, revision numbers, original source
       paths and message digests — never a tool blob key. The scan decodes only
       normalized artifact references, so reading any of them adds nothing.
       Leave them unclassified and the sweep's unclassified gate refuses every
       deletion in a workspace where a Keeper has memory. *)
  ; M.Keeper_files
      { suffix = Keeper_memory_os_current_layout.suffix
      ; reason = M.Writes_no_reference
      }
  ; M.Keeper_files
      { suffix = Keeper_memory_source_current.suffix
      ; reason = M.Writes_no_reference
      }
    (* Memory history events name a memory id, a trace id and a query. *)
  ; M.Keeper_files
      { suffix = Keeper_memory_os_events.suffix
      ; reason = M.Writes_no_reference
      }
    (* A commit log line carries facts, the write or adoption that caused it,
       offsets into the turn log and what the Keeper was doing — no tool blob
       key. The writer's lock is an empty file. *)
  ; M.Keeper_files
      { suffix = Librarian_log_store.suffix
      ; reason = M.Writes_no_reference
      }
  ; M.Keeper_files
      { suffix = Librarian_log_store.archive_suffix
      ; reason = M.Writes_no_reference
      }
  ; M.Keeper_files
      { suffix = Librarian_formation_archive.directory_suffix
      ; reason = M.Writes_no_reference
      }
  ; M.Keeper_files
      { suffix = Librarian_writer.lock_suffix
      ; reason = M.Writes_no_reference
      }
  ; M.Keeper_files
      { suffix = Keeper_memory_digest.suffix
      ; reason = M.Writes_no_reference
      }
  ; M.Keeper_files
      { suffix = Keeper_memory_search_index.db_suffix
      ; reason = M.Writes_no_reference
      }
    (* Per-Keeper compaction WAL stores immutable compaction anchors and the
       verbatim archived atoms. Scan both through the read-only SQLite decoder
       so their blob references stay sweep-protected and SQLite sidecars
       (-wal/-shm/-journal) stay classified. *)
  ; M.Decoded_keeper_files
      { suffix = Keeper_compaction.db_suffix
      ; decode = Keeper_compaction.decode_live_blob_references_json
      }
    (* Per-Keeper canonical turn WAL stores unified Agent Core HTTP and
       ACP/Official CLI turns for cross-runtime failover continuity. Scan live
       JSON payloads through the read-only SQLite decoder so any referenced
       tool blobs stay sweep-protected and SQLite sidecars stay classified. *)
  ; M.Decoded_keeper_files
      { suffix = Keeper_canonical_turn_store.db_suffix
      ; decode = Keeper_canonical_turn_store.decode_live_blob_references_json
      }
  ; finder_metadata
  ; unpublished_writes
  ]
;;

let scope =
  { M.workspace
  ; config_keepers_dir =
      (fun ~base_path -> Config_dir_resolver.keepers_dir_for_base_path ~base_path)
  ; config_keepers
  ; derived =
      [ M.Suffix File_lock_eio.lock_suffix
      ; M.Suffix Common.recovery_mirror_suffix
      ; M.Suffix Common.sqlite_wal_suffix
      ; M.Suffix Common.sqlite_shm_suffix
      ; M.Suffix Common.sqlite_journal_suffix
      ; M.Parsed Keeper_memory_os_current.rejected_base
      ]
  ; record_kind_is_receipt =
      (fun name ->
         Option.is_some (Keeper_tool_call_row.record_kind_of_string name))
  ; official_envelope_recognizer =
      (fun fields ->
         List.sort String.compare (List.map fst fields) = [ "message"; "schema" ]
         && List.assoc_opt "schema" fields
            = Some (`String Keeper_official_client_context_codec.schema))
  ; submitted_evidence_blob_of_yojson =
      Workspace_verification_store.submitted_evidence_blob_of_yojson
  }
;;
