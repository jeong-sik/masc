(** The top-level tables of runtime.toml that belong to a reader other than
    a provider's model bindings.

    A provider's bindings are a top-level table too, named after the provider
    id ([[codex.gpt-5.6]]). A provider called [voice] would make [[voice.tts]]
    both its bindings and the voice settings, so no provider may be called by
    any name here. Model ids never become top-level tables and may use
    these names.

    Each reader takes its table's name from {!key}, which keeps the spelling
    in one place and makes a new table something that is added here before
    anything reads it.

    All top-level runtime.toml tables (including typed runtime settings tables
    such as [wiki_contents], [maintenance], [transport], [turn], etc.)
    are declared here as the single source of truth. *)

type t =
  | Providers  (** the provider catalogue *)
  | Models  (** model declarations *)
  | Media_readers  (** external audio/document reader declarations *)
  | Model_sets  (** shared model lists referenced by providers *)
  | Runtime  (** default runtime, lanes, assignments *)
  | Exec  (** SSH execution endpoints *)
  | Egress  (** per-keeper egress allowances *)
  | Lsp  (** language servers *)
  | Typesafeai  (** the TypeSafeAI lane's destinations *)
  | Skills  (** skill sources *)
  | Fusion  (** Fusion presets and seats *)
  | Keeper_readers  (** who reads an Operator Keeper besides an Admin session *)
  | Voice  (** voice endpoints and keeper voices *)
  | Tui  (** picks the TUI keeps *)
  | Slack  (** the Slack connector *)
  | Discord  (** the Discord connector *)
  | Telegram  (** the Telegram connector *)
  | Imessage  (** the iMessage connector *)
  | Repositories  (** the pull-request reader *)
  | Browser  (** the browser lane *)
  | Machines  (** activity of the workspace MSX and DOS machines *)
  | Memory_os  (** keeper memory settings, and the judge scripts/memory_os_judge_eval.py reads *)
  | Keeper_settings  (** runtime.toml schema version metadata *)
  | Bootstrap  (** keeper lifecycle listener settings at server start *)
  | Reactive  (** reactive keeper turn settings *)
  | Autonomous  (** autonomous keeper turn settings *)
  | Heartbeat  (** keeper heartbeat cadence and keepalive settings *)
  | Wire_capture  (** wire capture diagnostic settings *)
  | Debug  (** keeper debug settings *)
  | Turn  (** keeper turn runtime settings *)
  | Supervisor  (** keeper supervisor settings *)
  | Metrics  (** keeper metrics rotation settings *)
  | Wiki_contents  (** wiki table-of-contents injection settings *)
  | Vision  (** keeper vision tool settings *)
  | Generated_media  (** keeper generated-media size settings *)
  | Peer_artifact  (** keeper artifact handoff size settings *)
  | Result_filter  (** limits of the stored-result filter *)
  | Attachments  (** durable attachment store size limits *)
  | Maintenance  (** JSONL retention and maintenance settings *)
  | Operator  (** operator snapshot cache settings *)
  | Host_pressure  (** host fd pressure poller settings *)
  | Transport  (** HTTP/2 and HTTPS transport settings *)
  | Sandbox  (** keeper sandbox and microVM settings *)
  | Web_search  (** web search provider settings *)
  | Otel  (** OpenTelemetry export settings *)
  | Dashboard  (** dashboard execution surface settings *)
  | Lane_addons  (** Lane Add-on container engine control settings *)
  | Session  (** MCP session lifetimes *)
  | Shutdown  (** graceful shutdown durations *)
  | Voice_bridge  (** voice bridge timeouts *)
  | Board  (** board persistence settings *)
  | Process_memory_log  (** the server's periodic memory log line *)
  | Official_clients  (** what MASC writes into an official client host's own home *)
  | Slack_socket  (** how often a Slack Socket Mode connection pings to prove it is alive *)
  | Discord_files  (** Discord file download and upload deadlines *)
  | Slack_files  (** how long a Slack file may take to come in or go out *)
  | Slack_events  (** how long a read from Slack may take before an event is acknowledged *)
  | Slack_caches  (** how long Slack users.info answers stay and how many viewing contexts are kept *)
  | Patch_walks  (** how many patch walks run at once and how long their answers stay *)
  | Graphql_hive  (** the GraphQL Hive target and the settings of each Hive feature *)
  | Keeper_oauth  (** how a Keeper's MCP server login registers and returns *)
  | Mcp_client  (** the names MASC gives itself as an MCP client *)
  | One_password  (** where the server reads 1Password references *)
[@@deriving enumerate]
(* [all] is generated, so a table added to [t] is in it. *)

val key : t -> string
(** The table's name as runtime.toml spells it. *)

val path : t -> string -> string
(** [path table rest] is [rest] under the table, dotted the way runtime.toml
    and its error locations spell it: [path Runtime "orders"] is
    ["runtime.orders"]. [rest] is used as written. *)

val of_key : string -> t option
(** The table a top-level name belongs to; [None] for any other name. *)
