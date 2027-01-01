module M = Tool_blob_maintenance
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

let execution_tree ?(exclude_directory = fun ~root:_ ~path:_ -> None) name =
  M.Store
    { name
    ; classification = M.In_scope (M.Classified_tree
        { databases = []
        ; classify_file = execution_file
        ; exclude_directory
        })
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

let request_records name =
  M.Store { name; classification = M.In_scope M.Request_records }
let payload_tree ?(retention = M.No_evictions) name =
  M.Store { name; classification = M.In_scope (M.Payload_tree retention) }
;;

let file name = M.Store { name; classification = M.In_scope M.File }
let excluded reason name = M.Store { name; classification = M.Excluded reason }
let no_reference = excluded M.Writes_no_reference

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

let classify ~registry entry =
  let name = Masc_entry.name entry in
  match (entry : Masc_entry.t) with
  | Gate -> tree name
  | Keepers ->
    M.Store
      { name
      ; classification = M.In_scope (M.Classified_tree
          { databases = []; classify_file = keeper_file; exclude_directory = keeper_directory })
      }
  (* The Discord inbox keeps its database beside the transcripts. Its rows are
     the only owner of what an admitted message names until the transcript has
     that message. *)
  | Keeper_chat ->
    M.Store
      { name
      ; classification = M.In_scope (M.Classified_tree
          { databases =
              [ { M.database_name = Keeper_discord_passive_inbox.database_name
                ; journal_name = Keeper_discord_passive_inbox.journal_name
                ; decode = Keeper_discord_passive_inbox.decode_live_blob_references_json
                }
              ]
          ; classify_file = (fun ~root:_ ~path:_ -> M.Record)
          ; exclude_directory = (fun ~root:_ ~path:_ -> None)
          })
      }
  (* The provenance index of each transcript: delivery keys, row ids and
     digests derived from the transcript, never a blob reference. *)
  | Keeper_chat_index -> no_reference name
  | Messages -> tree name
  | Traces -> execution_tree name
  | Keeper_msg_requests -> tree name
  (* Published reports own every revision, whatever chat or logs keep.
     Their bodies live in [Tool_blob_store]. *)
  | Published_artifacts -> tree name
  | Board_posts -> file name
  | Board_comments -> file name
  | Lane_addons -> lane_addons
  | Tool_blobs -> excluded M.Blob_store name
  | Tool_blob_maintenance -> excluded M.Sweep_record name
  | Memory_postcards -> excluded M.Other_media_store name
  | Memory_scenes -> excluded M.Other_media_store name
  | Attachments -> excluded M.Other_media_store name
  | Trajectories -> excluded M.Truncated_copies name
  (* Runtime diagnostic logs may carry formatted or truncated previews; no
     reader resolves blobs from logs/. *)
  | Logs -> excluded M.Truncated_copies name
  | Config -> excluded M.Operator_config name
  | Repos -> excluded M.Repository_mirror name
  (* Per-Keeper sandbox bundles and git clones; references inside are user
     or repository text, not MASC tool-blob ownership. *)
  | Playground -> excluded M.Repository_mirror name
  | Agents -> no_reference name
  | Workspace_state -> no_reference name
  | Tasks_archive -> no_reference name
  | Tasks -> no_reference name
  | Message_mention_outbox -> no_reference name
  | Message_mention_outbox_quarantine -> no_reference name
  | Board_reactions -> no_reference name
  | Board_sub_boards -> no_reference name
  | Board_votes -> no_reference name
  (* Records only deletion decision ids and target post/comment/sub-board
     ids; its [.lock] sidecar matches via [derived]. *)
  | Board_deletion -> no_reference name
  | Auth -> no_reference name
  (* The folder of the persons of a multi-account installation holds their
     logins, keys, Keeper conversations and the homes of their official
     clients. None writes a reference. A person's turn gives its client no
     tool of masc (an empty strict --mcp-config,
     test_server_preview_keeper_turn), so no
     output of a masc tool is stored for it. The person MCP answers with
     the text of its routes. *)
  | Accounts -> no_reference name
  (* Operator and Keeper vendor CLI homes under [.masc/official-clients/]
     (codex, claude, antigravity) hold logins,
     caches, symlinks, and vendor logs that MASC never resolves blobs from.
     MASC's own official-client outbox and consumed tool results sit under
     [keepers/], which remains in scope. *)
  | Official_clients -> excluded M.Vendor_client_home name
  | Searxng -> no_reference name
  | Tui -> no_reference name
  | Music -> no_reference name
  | Tui_account_login -> no_reference name
  | Tui_play_pending -> no_reference name
  | Tui_artifact_share_pending -> no_reference name
  | Constitution -> no_reference name
  | Locks -> no_reference name
  | Credentials -> no_reference name
  | Tmp -> no_reference name
  | Wiki -> no_reference name
  | Microvm -> no_reference name
  | Runtime -> no_reference name
  | Schedules -> no_reference name
  | Schedules_finished -> no_reference name
  | Schedule_notes -> no_reference name
  | Goals -> no_reference name
  | Goal_events -> no_reference name
  | Goal_measurements -> no_reference name
  | Goal_verifications -> no_reference name
  | Goal_verification_runs -> no_reference name
  | Goal_criterion_reviews -> no_reference name
  (* A request record names the text bodies it stored whole by their
     content address. The sweep counts those references: a body no record
     names any more becomes a candidate. The record also carries the
     producer's text, which is not read as markers. *)
  | Verifications -> request_records name
  (* Binary evidence bodies are files of the request directory. They
     reference no blob. *)
  | Evidence -> no_reference name
  | Verification_runs -> no_reference name
  | Exact_lane_runs -> no_reference name
  (* Exact-lane inputs embed Librarian working contexts, HITL tool inputs,
     and Board attention requests, which can carry tool blob references. *)
  | Exact_lane_run_payloads ->
    let during_scan ~root read =
      Exact_lane_run_registry.with_payload_removals (registry ()) ~root read
    in
    payload_tree ~retention:(M.Observed_evictions { during_scan }) name
  (* A row names its deliverable by content address only. The bundle goes
     to the checker box and is never put in the blob store: a submission
     is compared with it by packing its own snapshot again. *)
  | Keeper_check_runs -> no_reference name
  | Artifact_drafts -> no_reference name
  | Office_edits -> no_reference name
  | Artifacts -> no_reference name
  | Audio -> no_reference name
  | Voice_config -> no_reference name
  | Board_attention_candidates -> no_reference name
  | Board_attention_partitions -> no_reference name
  | Connector_names -> no_reference name
  | Execute_output -> no_reference name
  | External_attention -> no_reference name
  (* External_activity stores metadata and webhook event IDs, not blob handles. *)
  | External_activity -> no_reference name
  | Lane_webhook_inbound -> no_reference name
  | Keeper_forks -> no_reference name
  | Keeper_fork_walks -> no_reference name
  (* Operator-owned shared-folder declarations and S3 credentials. *)
  | Storage -> no_reference name
  (* Tool results are joined by [execution_id], never inline blob handles;
     [Attachment_emitted] carries [att_<64hex>] references. *)
  | Keeper_chat_events -> no_reference name
  | Keeper_turn_events -> no_reference name
  | Keeper_input_marker_key -> no_reference name
  | Keeper_exchange -> no_reference name
  | Patchbay -> no_reference name
  | Tls -> no_reference name
  (* Completion-review execution checkpoints persist [History.Stored] media
     references pointing into outer [.masc/tool_blobs]. The results of the
     review's own tool calls are in a store inside its folder: bodies of any
     type, not records. *)
  | Verifier_executions ->
    execution_tree name ~exclude_directory:(fun ~root ~path ->
      if Verifier_review_execution.is_result_store ~executions_root:root path
      then Some M.Private_blob_store
      else None)
  | Web_push -> no_reference name
  | Connectors -> no_reference name
  | Cache -> no_reference name
  | Identity -> no_reference name
  | Keeper_efficiency -> no_reference name
  | Keeper_volume_repairs -> no_reference name
  | Keeper_ask -> no_reference name
  | Microvm_shim_recovery -> no_reference name
  | Paused_work_dispositions -> no_reference name
  | Secrets -> no_reference name
  | Install_secrets -> no_reference name
  | Ssh -> no_reference name
  | Candle_ledger -> no_reference name
  | Current_tasks -> no_reference name
  | Trash -> no_reference name
  | Mcp_transport_sessions -> no_reference name
  | Masc_host_pressure -> no_reference name
  | Skills -> no_reference name
  | Skill_packages -> no_reference name
  | Dos -> no_reference name
  | Msx -> no_reference name
  | Fs_publication_recovery -> no_reference name
  | Metrics -> no_reference name
  | Operator -> no_reference name
  | Packages -> no_reference name
  | Play -> no_reference name
  | Presets -> no_reference name
  | Presets_staging -> no_reference name
  | Prompt_overrides -> no_reference name
  | Published_artifact_checks -> no_reference name
  | Runs -> no_reference name
  | Tool_metrics -> no_reference name
  | World_memory_db -> no_reference name
  | World_memory_reviews -> no_reference name
  | Workspace_memory -> no_reference name
  | Runtime_tools -> no_reference name
  (* A finished request keeps the tool's answer as it was given, so a
     reference in that answer lives as long as the record. *)
  | Mcp_tasks -> tree name
  (* A panel record has no field for a tool result. *)
  | Panel -> no_reference name
  (* A receipt keeps the digest of the reply it sent, not the reply. *)
  | Discord_operator_replies -> no_reference name
  (* A reading is named after its original's digest but does not own the
     original: Keeper_media_reading_maintenance removes the reading once
     no durable record holds the original. *)
  | Media_readings -> no_reference name
  (* Skill bodies from before an edit, like the skills themselves. *)
  | Skill_history -> no_reference name
  (* The digest of the last schema sent to Hive. *)
  | Graphql_hive -> no_reference name
  | Workspace_pool_disabled -> no_reference name
  (* A server starts beside this file only when it holds no setting. *)
  | Runtime_params -> no_reference name
  (* A receipt keeps the digest of what was asked, and how it ended. *)
  | Runtime_sample_receipts -> no_reference name
  (* The ledger of provider calls keeps digests of requests and keys. *)
  | Provider_dispatch | Provider_dispatch_witness -> no_reference name
  (* Copies a person saved from the TUI. *)
  | Exports -> no_reference name
;;

(* What no store of this build makes: names a grammar recognizes, and names that
   only a workspace from before still holds. *)
let others =
  [ finder_metadata
  ; unpublished_writes
  ; M.Names
      { matches = Runtime_antigravity_home.is_keeper_prepare_lock_name
      ; reason = M.Writes_no_reference
      }
    (* The voice session store was deleted; a workspace that ran it still has the
       directory, so the name stays a known writes-no-reference entry. *)
  ; no_reference "voice_sessions"
    (* Nothing writes this cache any more; a workspace from before still
       holds the file. *)
  ; no_reference "trajectory-summary-cache.json"
    (* Nor the line counts of the dated stores. *)
  ; no_reference "dated-jsonl-count-cache.json"
    (* Nor which browser Space a Goal was bound to. *)
  ; no_reference "browser_goal_spaces.json"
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
  ]
;;

let workspace ~registry =
  List.map dated_store Dated_jsonl.Store.Root.all
  @ List.map (classify ~registry) Masc_entry.all
  @ others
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

let make_scope ~registry =
  { M.workspace = workspace ~registry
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

let scope = make_scope ~registry:Exact_lane_run_registry.global
let for_registry registry = make_scope ~registry:(fun () -> registry)
