(** The files and folders this build makes directly below [<base>/.masc].

    A new store adds its name here. [Server_tool_blob_scope] matches on every
    case, so the build fails until it says whether the store can refer to a
    tool result. A name the cleanup of old tool results does not know stops all
    of it.

    The dated stores have their own list, [Dated_jsonl.Store.Root]. *)

type t =
  | Accounts
  | Agents
  | Artifact_drafts
  | Artifacts
  | Attachments
  | Audio
  | Auth
  | Board_attention_candidates
  | Board_attention_partitions
  | Board_comments
  | Board_deletion
  | Board_posts
  | Board_reactions
  | Board_sub_boards
  | Board_votes
  | Browser_goal_spaces
  | Cache
  | Candle_ledger
  | Config
  | Connector_names
  | Connectors
  | Constitution
  | Credentials
  | Current_tasks
  | Discord_operator_replies
  | Dos
  | Evidence
  | Exact_lane_run_payloads
  | Exact_lane_runs
  | Execute_output
  | Exports
  | External_activity
  | External_attention
  | Fs_publication_recovery
  | Gate
  | Goal_criterion_reviews
  | Goal_events
  | Goal_measurements
  | Goal_verification_runs
  | Goal_verifications
  | Goals
  | Graphql_hive
  | Identity
  | Install_secrets
  | Keeper_ask
  | Keeper_chat
  | Keeper_chat_events
  | Keeper_chat_index
  | Keeper_check_runs
  | Keeper_efficiency
  | Keeper_exchange
  | Keeper_fork_walks
  | Keeper_forks
  | Keeper_input_marker_key
  | Keeper_msg_requests
  | Keeper_turn_events
  | Keeper_volume_repairs
  | Keepers
  | Lane_addons
  | Lane_webhook_inbound
  | Locks
  | Logs
  | Masc_host_pressure
  | Mcp_tasks
  | Mcp_transport_sessions
  | Media_readings
  | Memory_postcards
  | Memory_scenes
  | Message_mention_outbox
  | Message_mention_outbox_quarantine
  | Messages
  | Metrics
  | Microvm
  | Microvm_shim_recovery
  | Msx
  | Music
  | Office_edits
  | Official_clients
  | Operator
  | Packages
  | Panel
  | Patchbay
  | Paused_work_dispositions
  | Play
  | Playground
  | Presets
  | Presets_staging
  | Prompt_overrides
  | Provider_dispatch
  | Provider_dispatch_witness
  | Published_artifact_checks
  | Published_artifacts
  | Repos
  | Runs
  | Runtime
  | Runtime_params
  | Runtime_sample_receipts
  | Runtime_tools
  | Schedule_notes
  | Schedules
  | Schedules_finished
  | Searxng
  | Secrets
  | Skill_history
  | Skill_packages
  | Skills
  | Ssh
  | Storage
  | Tasks
  | Tasks_archive
  | Tls
  | Tmp
  | Tool_blob_maintenance
  | Tool_blobs
  | Tool_metrics
  | Traces
  | Trajectories
  | Trash
  | Tui
  | Tui_account_login
  | Tui_artifact_share_pending
  | Tui_play_pending
  | Verification_runs
  | Verifications
  | Verifier_executions
  | Voice_config
  | Web_push
  | Wiki
  | Workspace_memory
  | Workspace_pool_disabled
  | Workspace_state
  | World_memory_db
  | World_memory_reviews

val all : t list
(** Every name, derived from the constructors. *)

val name : t -> string
(** The entry's name on disk. *)
