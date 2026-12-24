type t =
  | Providers
  | Media_readers
  | Runtime
  | Exec
  | Egress
  | Lsp
  | Typesafeai
  | Skills
  | Fusion
  | Keeper_readers
  | Voice
  | Tui
  | Slack
  | Discord
  | Telegram
  | Imessage
  | Repositories
  | Browser
  | Machines
  | Memory_os
  | Keeper_settings
  | Bootstrap
  | Reactive
  | Autonomous
  | Heartbeat
  | Wire_capture
  | Debug
  | Turn
  | Approval
  | Supervisor
  | Metrics
  | Wiki_contents
  | Vision
  | Generated_media
  | Peer_artifact
  | Result_filter
  | Attachments
  | Maintenance
  | Workspace_cleanup
  | Operator
  | Host_pressure
  | Transport
  | Sandbox
  | Web_search
  | Otel
  | Dashboard
  | Lane_addons
  | Session
  | Shutdown
  | Voice_bridge
  | Board
  | Process_memory_log
  | Official_clients
  | Slack_socket
  | Discord_files
  | Slack_files
  | Slack_events
  | Slack_caches
  | Patch_walks
  | Graphql_hive
  | Keeper_oauth
  | Mcp_client
  | One_password
[@@deriving enumerate]

let key = function
  | Providers -> "providers"
  | Media_readers -> "media_readers"
  | Runtime -> "runtime"
  | Exec -> "exec"
  | Egress -> "egress"
  | Lsp -> "lsp"
  | Typesafeai -> "typesafeai"
  | Skills -> "skills"
  | Fusion -> "fusion"
  | Keeper_readers -> "keeper_readers"
  | Voice -> "voice"
  | Tui -> "tui"
  | Slack -> "slack"
  | Discord -> "discord"
  | Telegram -> "telegram"
  | Imessage -> "imessage"
  | Repositories -> "repositories"
  | Browser -> "browser"
  | Machines -> "machines"
  | Memory_os -> "memory_os"
  | Keeper_settings -> "keeper_settings"
  | Bootstrap -> "bootstrap"
  | Reactive -> "reactive"
  | Autonomous -> "autonomous"
  | Heartbeat -> "heartbeat"
  | Wire_capture -> "wire_capture"
  | Debug -> "debug"
  | Turn -> "turn"
  | Approval -> "approval"
  | Supervisor -> "supervisor"
  | Metrics -> "metrics"
  | Wiki_contents -> "wiki_contents"
  | Vision -> "vision"
  | Generated_media -> "generated_media"
  | Peer_artifact -> "peer_artifact"
  | Result_filter -> "result_filter"
  | Attachments -> "attachments"
  | Maintenance -> "maintenance"
  | Workspace_cleanup -> "workspace_cleanup"
  | Operator -> "operator"
  | Host_pressure -> "host_pressure"
  | Transport -> "transport"
  | Sandbox -> "sandbox"
  | Web_search -> "web_search"
  | Otel -> "otel"
  | Dashboard -> "dashboard"
  | Lane_addons -> "lane_addons"
  | Session -> "session"
  | Shutdown -> "shutdown"
  | Voice_bridge -> "voice_bridge"
  | Board -> "board"
  | Process_memory_log -> "process_memory_log"
  | Official_clients -> "official_clients"
  | Slack_socket -> "slack_socket"
  | Discord_files -> "discord_files"
  | Slack_files -> "slack_files"
  | Slack_events -> "slack_events"
  | Slack_caches -> "slack_caches"
  | Patch_walks -> "patch_walks"
  | Graphql_hive -> "graphql_hive"
  | Keeper_oauth -> "keeper_oauth"
  | Mcp_client -> "mcp_client"
  | One_password -> "one_password"
;;

let path table rest = key table ^ "." ^ rest

(* Read back through [key], so the spelling above is the only one. *)
let of_key name = List.find_opt (fun table -> String.equal (key table) name) all
