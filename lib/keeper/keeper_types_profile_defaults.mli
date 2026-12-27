(** Keeper profile default records and derived AGENT_CORE context. *)

type keeper_profile_defaults = {
  id : Ids.Keeper_id.t option;
  manifest_path : string option;
  group : string option;
  instructions : string option;
  activation_mode : Keeper_activation_mode.t option;
  mention_targets : string list;
  board_interests : string list;
  sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option;
  sandbox_image : string option;
  network_mode : Keeper_types_profile_sandbox.network_mode option;
  remote_endpoint : string option;
  microvm_backend : Keeper_microvm_backend.t option;
  microvm_memory : Keeper_microvm_guest_size.memory option;
  microvm_cpus : Keeper_microvm_guest_size.cpus option;
  docker_limits : Keeper_docker_limits.t;
  observation_run : Keeper_types_profile_sandbox.observation_run option;
      (** Which box a tool_execute runs in before the judge is
          asked. [None] is [Observe]; read where the route is built. *)
  max_context_override : int option;
  telemetry_feedback_enabled : bool option;
  telemetry_feedback_window_hours : int option;
  always_allow : bool option;
  voice_always_allow : bool option;
  masc_tools_enabled : bool option;
  (* How much of an official client's built-in tool surface this
     keeper may use. [None] keeps each runtime's own default posture. *)
  native_tool_posture : Runtime_native_tools.posture option;
  (* Which Claude Code settings layers the CLI may load. [None] keeps the
     no-layer default; a non-empty list is admitted only for Yolo keepers
     (a loaded layer can carry skills/hooks that execute outside the MASC
     approval gate). *)
  (** Profile-only Keeper Skill selection. [None] exposes all names; [Some []]
      exposes none. Names use exact equality against canonical Skill names. *)
  skill_names : string list option;
  attached_tool_allow : string list option;
      (** Which of the attached services' tools this keeper takes.
          [None] is the whole offering, which is what a keeper got before
          this field existed; [Some []] is none of them. Attached tools
          only -- built-ins defer globally through [defer_loading] or per
          keeper through [tool_deny]. *)
  tool_deny : string list;
      (** Built-in tools this keeper never offers the model, named by their
          model-visible name (e.g. ["keeper_fork";
          "masc_keeper_delegate"]). Absent and explicit [] both deny nothing,
          so unlike [skill_names] this is a plain list. The capability
          surface drops the descriptor entirely: the tool is neither listed
          to the model nor present in the turn's dispatch bundle. *)
  mcp_servers : Runtime_external_mcp_server.t list;
      (** Remote MCP servers this keeper's official client connects to next to
          masc's own, from [[keeper.tools.mcp_servers]]. Only Claude Code turns
          launch them today. Their calls do not pass through masc tool handlers
          or the Gate. *)
  meter : bool option;
      (** [Some true] puts the Keeper's meter line ({!Prompt_block_id.Meter})
          on every Agent Core request of its turns. [None] and [Some false]
          carry none. *)
  (* Keeper runtime assignment lives in runtime.toml [[runtime.assignments]]. *)
}

val empty_keeper_profile_defaults : keeper_profile_defaults

val default_telemetry_feedback_window_hours : int
(** What [telemetry_feedback_window_hours] is when the key is absent. *)

val max_telemetry_feedback_window_hours : int
(** The longest window a turn summarizes: one week. *)

val normalize_keeper_group : string option -> string option
(** Trim a configured group name. A missing or blank group is [None]. *)

val normalize_remote_endpoint : string option -> string option
(** Trim a configured [remote_endpoint]. A missing or blank one is [None]: the
    Keeper names no endpoint. Every reader of the field goes through this, so
    dispatch and the screens agree on which endpoint a Keeper names. *)
