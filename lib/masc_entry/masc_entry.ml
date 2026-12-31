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
[@@deriving enumerate]

let name = function
  | Accounts -> "accounts"
  | Agents -> "agents"
  | Artifact_drafts -> "artifact_drafts"
  | Artifacts -> "artifacts"
  | Attachments -> "attachments"
  | Audio -> "audio"
  | Auth -> "auth"
  | Board_attention_candidates -> "board_attention_candidates"
  | Board_attention_partitions -> "board_attention_partitions"
  | Board_comments -> "board_comments.jsonl"
  | Board_deletion -> "board_deletion.jsonl"
  | Board_posts -> "board_posts.jsonl"
  | Board_reactions -> "board_reactions.jsonl"
  | Board_sub_boards -> "board_sub_boards.jsonl"
  | Board_votes -> "board_votes.jsonl"
  | Browser_goal_spaces -> "browser_goal_spaces.json"
  | Cache -> "cache"
  | Candle_ledger -> "candle-ledger.jsonl"
  | Config -> "config"
  | Connector_names -> "connector_names"
  | Connectors -> "connectors"
  | Constitution -> "constitution"
  | Credentials -> "credentials"
  | Current_tasks -> "current_tasks"
  | Discord_operator_replies -> "discord-operator-replies"
  | Dos -> "dos"
  | Evidence -> "evidence"
  | Exact_lane_run_payloads -> "exact-lane-run-payloads-v7"
  | Exact_lane_runs -> "exact-lane-runs-v7.jsonl"
  | Execute_output -> "execute_output"
  | Exports -> "exports"
  | External_activity -> "external-activity.sqlite3"
  | External_attention -> "external_attention"
  | Fs_publication_recovery -> "fs-publication-recovery"
  | Gate -> "gate"
  | Goal_criterion_reviews -> "goal_criterion_reviews.json"
  | Goal_events -> "goal_events.jsonl"
  | Goal_measurements -> "goal_measurements.json"
  | Goal_verification_runs -> "goal-verification-runs.jsonl"
  | Goal_verifications -> "goal_verifications.json"
  | Goals -> "goals.json"
  | Graphql_hive -> "graphql-hive"
  | Identity -> "identity"
  | Install_secrets -> "install-secrets"
  | Keeper_ask -> "keeper_ask"
  | Keeper_chat -> "keeper_chat"
  | Keeper_chat_events -> "keeper_chat_events"
  | Keeper_chat_index -> "keeper_chat_index"
  | Keeper_check_runs -> "keeper-check-runs.jsonl"
  | Keeper_efficiency -> "keeper-efficiency"
  | Keeper_exchange -> "keeper-exchange"
  | Keeper_fork_walks -> "keeper-fork-walks"
  | Keeper_forks -> "keeper-forks.sqlite3"
  | Keeper_input_marker_key -> "keeper_input_marker.key"
  | Keeper_msg_requests -> "keeper_msg_requests"
  | Keeper_turn_events -> "keeper_turn_events"
  | Keeper_volume_repairs -> "keeper-volume-repairs"
  | Keepers -> "keepers"
  | Lane_addons -> "lane-addons"
  | Lane_webhook_inbound -> "lane-webhook-inbound.sqlite3"
  | Locks -> "locks"
  | Logs -> "logs"
  | Masc_host_pressure -> "masc-host-pressure.state"
  | Mcp_tasks -> "mcp-tasks"
  | Mcp_transport_sessions -> "mcp_transport_sessions.json"
  | Media_readings -> "media-readings"
  | Memory_postcards -> "memory-postcards"
  | Memory_scenes -> "memory-scenes"
  | Message_mention_outbox -> "message-mention-outbox"
  | Message_mention_outbox_quarantine -> "message-mention-outbox-quarantine"
  | Messages -> "messages"
  | Metrics -> "metrics"
  | Microvm -> "microvm"
  | Microvm_shim_recovery -> "microvm-shim-recovery"
  | Msx -> "msx"
  | Music -> "music"
  | Office_edits -> "office_edits"
  | Official_clients -> "official-clients"
  | Operator -> "operator"
  | Packages -> "packages"
  | Panel -> "panel"
  | Patchbay -> "patchbay"
  | Paused_work_dispositions -> "paused-work-dispositions-v9"
  | Play -> "play"
  | Playground -> "playground"
  | Presets -> "presets"
  | Presets_staging -> "presets-staging"
  | Prompt_overrides -> "prompt_overrides.json"
  | Provider_dispatch -> "provider-dispatch.sqlite3"
  | Provider_dispatch_witness -> "provider-dispatch-witness.sqlite3"
  | Published_artifact_checks -> "published_artifact_checks"
  | Published_artifacts -> "published_artifacts"
  | Repos -> "repos"
  | Runs -> "runs"
  | Runtime -> "runtime"
  | Runtime_params -> "runtime_params.json"
  | Runtime_sample_receipts -> "runtime-sample-receipts"
  | Runtime_tools -> "runtime-tools"
  | Schedule_notes -> "schedule_notes.jsonl"
  | Schedules -> "schedules.json"
  | Schedules_finished -> "schedules-finished.json"
  | Searxng -> "searxng"
  | Secrets -> "secrets"
  | Skill_history -> "skill-history"
  | Skill_packages -> "skill-packages"
  | Skills -> "skills"
  | Ssh -> "ssh"
  | Storage -> "storage"
  | Tasks -> "tasks"
  | Tasks_archive -> "tasks-archive.json"
  | Tls -> "tls"
  | Tmp -> "tmp"
  | Tool_blob_maintenance -> "tool_blob_maintenance"
  | Tool_blobs -> "tool_blobs"
  | Tool_metrics -> "tool-metrics.sqlite3"
  | Traces -> "traces"
  | Trajectories -> "trajectories"
  | Trash -> "_trash"
  | Tui -> "tui"
  | Tui_account_login -> "tui-account-login.json"
  | Tui_artifact_share_pending -> "tui-artifact-share-pending.jsonl"
  | Tui_play_pending -> "tui-play-pending.jsonl"
  | Verification_runs -> "verification-runs.jsonl"
  | Verifications -> "verifications"
  | Verifier_executions -> "verifier-executions"
  | Voice_config -> "voice_config.json"
  | Web_push -> "web_push"
  | Wiki -> "wiki"
  | Workspace_memory -> "workspace-memory"
  | Workspace_pool_disabled -> "workspace-pool.disabled"
  | Workspace_state -> "state.json"
  | World_memory_db -> "world_memory.db"
  | World_memory_reviews -> "world_memory_reviews"
;;
