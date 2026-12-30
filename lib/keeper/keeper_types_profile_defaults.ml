type attached_tool_loading =
  | Attached_deferred
  | Attached_eager

let attached_tool_loading_to_string = function
  | Attached_deferred -> "deferred"
  | Attached_eager -> "eager"
;;

let attached_tool_loading_of_string = function
  | "deferred" -> Some Attached_deferred
  | "eager" -> Some Attached_eager
  | _ -> None
;;

let all_attached_tool_loadings = [ Attached_deferred; Attached_eager ]

let valid_attached_tool_loading_strings =
  List.map attached_tool_loading_to_string all_attached_tool_loadings
;;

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
  (* Phase 1 SSH lane: name of the [exec.ssh.endpoints.<name>] registry
     entry a [Remote_ssh] keeper dispatches through. Required when
     [sandbox_profile] is [Remote_ssh] — enforced at meta validation with
     [remote_ssh_endpoint_missing]; the registry itself arrives with
     Phase 1 task 2. *)
  remote_endpoint : string option;
  microvm_backend : Keeper_microvm_backend.t option;
  microvm_memory : Keeper_microvm_guest_size.memory option;
  microvm_cpus : Keeper_microvm_guest_size.cpus option;
  docker_limits : Keeper_docker_limits.t;
  (* Which box a tool_execute runs in before the judge is
     asked. [None] is [Observe]. Read where the route is built, not carried
     on keeper meta, as [remote_endpoint] is. *)
  observation_run : Keeper_types_profile_sandbox.observation_run option;
  max_context_override : int option;
  (* Telemetry Feedback — inject behavioral stats into keeper context *)
  telemetry_feedback_enabled : bool option;
  telemetry_feedback_window_hours : int option;
  always_allow : bool option;
  voice_always_allow : bool option;
  masc_tools_enabled : bool option;
  (* How much of an official client's built-in tool surface this
     keeper may use. [None] keeps each runtime's own default posture. *)
  native_tool_posture : Runtime_native_tools.posture option;
  (* Profile-only Skill selection; explicit empty is distinct from absence. *)
  skill_names : string list option;
  (* Which of the attached services' tools this keeper takes.
     [None] is every tool the attached providers offer, which is what a
     keeper got before this field existed. Attached tools only: built-ins
     defer globally through [defer_loading] or per keeper through
     [tool_deny], and two axes over one attached tool would leave no way to
     read which one held it back. *)
  attached_tool_allow : string list option;
  (* How attached-service schemas load on a turn. [None] keeps the
     [Attached_deferred] default; [Some Attached_eager] sends attached
     schemas upfront without [keeper_tool_search]. *)
  attached_tool_loading : attached_tool_loading option;
  (* Built-in model-visible tools (and [addon:NAME] selectors) this keeper
     admits. [None] admits every model-visible descriptor; [Some []] admits
     none while keeping attached services active. [tool_deny] narrows it. *)
  tool_allow : string list option;
  (* Whether this Keeper gets the tools and Skills that see and use the apps of
     the Mac that masc runs on. [None] is no. *)
  mac_apps : bool option;
  (* Built-in tools this keeper never offers the model, named by their
     model-visible name (e.g. ["keeper_fork"; "masc_keeper_delegate"]).
     Absent and explicit [] both deny nothing, so unlike [skill_names] this is
     a plain list. The capability surface drops the descriptor entirely: the
     tool is neither listed to the model nor present in the turn's dispatch
     bundle. *)
  tool_deny : string list;
  (* Remote MCP servers this keeper's official client connects to next to
     masc's own, from [[keeper.tools.mcp_servers]]. Their calls do not pass
     through masc tool handlers or the Gate. *)
  mcp_servers : Runtime_external_mcp_server.t list;
  (* [Some true] puts the meter line on every Agent Core request. *)
  meter : bool option;
}

let empty_keeper_profile_defaults =
  {
    id = None;
    manifest_path = None;
    group = None;
    instructions = None;
    activation_mode = None;
    mention_targets = [];
    board_interests = [];
    sandbox_profile = None;
    sandbox_image = None;
    network_mode = None;
    remote_endpoint = None;
    microvm_backend = None;
    microvm_memory = None;
    microvm_cpus = None;
    docker_limits = Keeper_docker_limits.inherited;
    observation_run = None;
    max_context_override = None;
    telemetry_feedback_enabled = None;
    telemetry_feedback_window_hours = None;
    always_allow = None;
    voice_always_allow = None;
    masc_tools_enabled = None;
    native_tool_posture = None;
    skill_names = None;
    attached_tool_allow = None;
    attached_tool_loading = None;
    tool_allow = None;
    mac_apps = None;
    tool_deny = [];
    mcp_servers = [];
    meter = None;
  }
;;

let trimmed_nonblank value =
  Option.bind value (fun text ->
    let trimmed = String.trim text in
    if String.equal trimmed "" then None else Some trimmed)
;;

let normalize_keeper_group = trimmed_nonblank
let normalize_remote_endpoint = trimmed_nonblank

let default_telemetry_feedback_window_hours = 24
let max_telemetry_feedback_window_hours = 7 * 24
