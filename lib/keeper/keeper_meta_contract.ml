(** Keeper meta policy/runtime contract and pure helpers.

    Included by [Keeper_types] so existing [Keeper_types.*] callers keep
    their public API while the type-heavy contract is separated from JSON
    parsing and store I/O. *)

open Keeper_types_profile

let now_iso () = Masc_domain.now_iso ()

(* -- Policy types (remain in keeper_meta top-level) -- *)

type proactive_cycle_outcome =
  | Proactive_never_started
  | Proactive_unknown
  | Proactive_silent
  | Proactive_text_response
  | Proactive_tool_use
  | Proactive_mixed_response
  | Proactive_error
  | Proactive_rested
[@@deriving enumerate]

(* -- Runtime types (moved into agent_runtime_state) -- *)

type proactive_runtime =
  { count_total : int
  ; last_ts : float
  ; visible_count_total : int
  ; last_visible_ts : float
  ; last_outcome : proactive_cycle_outcome
  ; last_reason : string
  ; last_preview : string
  }

(* ── Structured blocker classification ──────────────────────── *)

type usage_metrics =
  { total_turns : int
  ; total_input_tokens : int
  ; total_output_tokens : int
  ; total_tokens : int
  ; total_cost_usd : Keeper_cost_coverage.t
  ; last_turn_ts : float
  ; last_input_tokens : int
  ; last_output_tokens : int
  ; last_total_tokens : int
  ; last_usage_reported_at : float option
  ; last_latency_ms : int
  }

let with_last_reported_usage metrics ~(usage : Turn_record.usage) ~observed_at =
  let measured =
    match usage.scope, usage.input_provenance with
    | Runtime_usage_scope.Per_request, Some Turn_input_provenance.Measured_request -> true
    | (Turn_total | Conversation_cumulative), None -> true
    | Per_request, (None | Some (Context_estimate | Agent_held_context))
    | (Turn_total | Conversation_cumulative), Some _
    | Usage_scope_unavailable, _ -> false
  in
  match usage.input_tokens, usage.output_tokens with
  | Some input, Some output
    when measured && input >= 0 && output >= 0 && input <= max_int - output ->
    { metrics with
      last_input_tokens = input
    ; last_output_tokens = output
    ; last_total_tokens = input + output
    ; last_usage_reported_at = Some observed_at
    }
  | (Some _ | None), _ -> metrics
;;

type agent_runtime_state =
  { usage : usage_metrics
  ; usage_cursor : Keeper_usage_resolution.cursors
  ; last_usage_resolution : Keeper_usage_resolution.t option
  ; proactive_rt : proactive_runtime
  ; trace_id : Keeper_id.Trace_id.t
 ; last_turn_id : int
  ; message_scope_ack_id : string option
    (** Stable chat-row id of the newest message-scope row actually injected
        into a completed Keeper turn. Rows after this id remain pending. *)
  }

type keeper_meta =
  { (* -- Identity & profile -- *)
    id : Ids.Keeper_id.t option [@default None]
  ; name : string
  ; instructions : string
  ; (* -- Policy -- *)
    sandbox_profile : Keeper_types_profile.sandbox_profile
  ; sandbox_image : string option
  ; network_mode : Keeper_types_profile.network_mode
  ; microvm_backend : Keeper_microvm_backend.t option
  ; microvm_memory : Keeper_microvm_guest_size.memory option
  ; microvm_cpus : Keeper_microvm_guest_size.cpus option
  ; docker_limits : Keeper_docker_limits.t
  ; mention_targets : string list
  ; board_interests : string list
  ; (* -- Lifecycle -- *)
    created_at : string
  ; updated_at : string
  ; (* -- Performance & Limits -- *)
    max_context_override : int option
  ; (* -- Operational control (top-level, not runtime) -- *)
    paused : bool
  ; latched_reason : Keeper_latched_reason.t option
    (** Typed companion to [paused]: the operator pause that set it
        ([Keeper_latched_reason.Operator_paused]). [None] while paused is a
        fail-closed unclassified state that requires operator action. *)
  ; activation_mode : Keeper_activation_mode.t
  ; current_task_id : Keeper_id.Task_id.t option
    (** Currently claimed task ID for cost attribution.
      Set when keeper claims a task; cleared on masc_transition action=done.
      Propagated to trajectory accumulator for per-task cost tracking. *)
  ; telemetry_feedback_enabled : bool option
  ; telemetry_feedback_window_hours : int option
  ; always_allow : bool option
  ; voice_always_allow : bool option
  ; masc_tools_enabled : bool option
  ; (* -- Agent runtime state (usage, tracing, autonomy metrics) -- *)
    runtime : agent_runtime_state
  ; (* -- Identity & concurrency -- *)
    keeper_id : Keeper_id.Uid.t option
  }

(* Sanctioned generic unpause transform. Every latch this type can carry is an
   explicit operator pause, so resume clears it. *)
let mark_resumed (m : keeper_meta) : keeper_meta =
  { m with
    paused = false
  ; latched_reason = None
  }
;;

let apply_profile_default opt current =
  match opt with
  | Some value -> value
  | None -> current
;;

let declared_or_live (defaults : Keeper_types_profile.keeper_profile_defaults) declared live =
  match declared, defaults.manifest_path with
  | Some _, _ | None, Some _ -> declared
  | None, None -> live
;;

let missing_required_sandbox_profile_error ~keeper_name
    (defaults : Keeper_types_profile.keeper_profile_defaults) =
  let manifest_hint =
    match defaults.manifest_path with
    | Some path -> Printf.sprintf " (loaded from %s)" path
    | None -> ""
  in
  Printf.sprintf
    "keeper %s rejected: sandbox_profile is required (allowed: %s)%s. \
     Add e.g. `sandbox_profile = \"docker\"` to the keeper TOML."
    keeper_name
    (String.concat ", " Keeper_types_profile.valid_sandbox_profile_strings)
    manifest_hint
;;

(* #37523. A profile that runs a container has to name the image it runs in,
   the same way it has to name the profile. Filling the gap with the general
   image looked like the safe answer, but that image carries no language
   toolchain, and in 2026-09 five Keepers whose instructions ran pnpm or dune
   came up on it and met `command not found` in their first turn. Nothing
   upstream of the turn said the image had been chosen for them. A Keeper
   that wants the general image names it by its catalog name; that is a
   choice on record rather than a default nobody made. This asks only that a
   name is there. Whether the name resolves to a build on this host is asked
   where the Keeper boots and at keeper up
   ([Keeper_sandbox_image_admission]). Remote_ssh runs on a host, not from an
   image, so it is not asked. *)
let missing_required_sandbox_image_error ~keeper_name
    (sandbox_profile : Keeper_types_profile.sandbox_profile)
    (defaults : Keeper_types_profile.keeper_profile_defaults) =
  match sandbox_profile with
  | Remote_ssh -> None
  | Docker | Micro_vm ->
    (match Option.map String.trim defaults.sandbox_image with
     | Some tag when not (String.equal tag "") -> None
     | Some _ | None ->
       let manifest_hint =
         match defaults.manifest_path with
         | Some path -> Printf.sprintf " (loaded from %s)" path
         | None -> ""
       in
       Some
         (Printf.sprintf
            "keeper %s rejected: sandbox_image is required for sandbox_profile \
             %S%s. Add e.g. `sandbox_image = \"%s\"` to the keeper TOML, a \
             name from the host's image catalog (sandbox-images.toml); that \
             image has no language toolchain, so a Keeper that builds code \
             names an image that carries one."
            keeper_name
            (Keeper_types_profile.sandbox_profile_to_string sandbox_profile)
            manifest_hint
            Keeper_sandbox_image_version.(base_embedded.name)))
;;

(* RFC-0405. The keeper TOML names the runtime; a keeper that names none takes
   the host's. Keeper-up reads this to find the image store a new guest would
   start from, so it cannot drift from what the overlay below resolves. *)
let microvm_backend_for_profile ~sandbox_profile declared =
  match (sandbox_profile : Keeper_types_profile.sandbox_profile), declared with
  | Micro_vm, Some _ -> declared
  | Micro_vm, None -> Keeper_microvm_backend.default_for_host ()
  | (Docker | Remote_ssh), (None | Some _) -> None
;;

let microvm_backend_of_profile_defaults
    (defaults : Keeper_types_profile.keeper_profile_defaults) =
  microvm_backend_for_profile ~sandbox_profile:Micro_vm defaults.microvm_backend
;;

(* The profile facts boot refuses a Keeper without, in boot's order: a
   profile; for [Remote_ssh], the endpoint it dispatches to; for [Micro_vm], a
   runtime on this host; for a profile that starts a container, an image
   name. The dashboard's create asks the same, so a Keeper it writes boots. *)
let sandbox_profile_admission ~keeper_name
    (defaults : Keeper_types_profile.keeper_profile_defaults)
  : (Keeper_types_profile.sandbox_profile, Keeper_toml_key.t * string) result =
  let open Keeper_types_profile in
  let refuse field message = Error (field, message) in
  match defaults.sandbox_profile with
  (* [meta.sandbox_profile] is the JSON decoder's placeholder, not a
     declaration, so a keeper with no declared profile has no profile. *)
  | None ->
      refuse Keeper_toml_key.Sandbox_profile
        (missing_required_sandbox_profile_error ~keeper_name defaults)
  (* Phase 1 SSH lane: [Remote_ssh] is the intended new lane, so the local
     gate must NOT reject it — but it is undispatchable without the
     [remote_endpoint] naming its [exec.ssh.endpoints.<name>] registry
     entry, so config-load validation fails closed here instead of
     letting the keeper boot into a dispatch that can only error. A blank
     or whitespace-only value counts as missing (same trim idiom as
     [runtime_id] below). The masc_keeper_up tool-arg side of this check
     is Phase 1 task 9. *)
  | Some Remote_ssh
    when (match defaults.remote_endpoint with
          | None -> true
          | Some endpoint -> String.trim endpoint = "") ->
      refuse Keeper_toml_key.Remote_endpoint
        (Printf.sprintf
           "keeper %s rejected: remote_ssh_endpoint_missing: sandbox_profile \
            \"remote_ssh\" requires remote_endpoint = \"<name>\" in the keeper \
            TOML (registry: [exec.ssh.endpoints.<name>] in runtime config)"
           keeper_name)
  (* RFC-0405. Micro_vm says the tree sits on a guest behind a hypervisor; a
     runtime has to supply one. macOS has an assumed answer, other hosts do
     not, and a keeper whose TOML names none there would otherwise boot into
     a dispatch that can only error. Refusing names both ways out — declare a
     backend, or use a profile this host can serve — rather than handing the
     keeper an isolation weaker than the one it asked for. *)
  | Some Micro_vm
    when Option.is_none (microvm_backend_of_profile_defaults defaults) ->
      refuse Keeper_toml_key.Microvm_backend
        (Printf.sprintf
           "keeper %s rejected: microvm_backend_unresolved: sandbox_profile \
            \"microvm\" has no runtime on this host. Set microvm_backend to \
            one of: %s, or declare a sandbox_profile this host can serve"
           keeper_name
           (String.concat ", " Keeper_microvm_backend.valid_strings))
  | Some ((Docker | Micro_vm | Remote_ssh) as sandbox_profile) ->
    (match missing_required_sandbox_image_error ~keeper_name sandbox_profile defaults with
     | Some reason -> refuse Keeper_toml_key.Sandbox_image reason
     | None -> Ok sandbox_profile)
;;

let docker_limits_for ~(sandbox_profile : Keeper_types_profile.sandbox_profile)
    (defaults : Keeper_types_profile.keeper_profile_defaults) =
  match sandbox_profile with
  | Docker -> defaults.docker_limits
  | Micro_vm | Remote_ssh -> Keeper_docker_limits.inherited
;;

let effective_meta_of_profile_defaults
    (defaults : Keeper_types_profile.keeper_profile_defaults)
    (meta : keeper_meta) : (keeper_meta, string) result =
  let open Keeper_types_profile in
  let has_profile_source = Option.is_some defaults.manifest_path in
  match sandbox_profile_admission ~keeper_name:meta.name defaults with
  | Error (_, reason) -> Error reason
  | Ok sandbox_profile ->
      let default_network_mode =
        if has_profile_source then default_network_mode_for_profile sandbox_profile
        else meta.network_mode
      in
      let network_mode =
        apply_profile_default defaults.network_mode default_network_mode
      in
      Ok
        { meta with
          instructions =
            apply_profile_default defaults.instructions meta.instructions;
          activation_mode =
            apply_profile_default defaults.activation_mode meta.activation_mode;
          mention_targets =
            (match defaults.mention_targets with
             | [] -> meta.mention_targets
             | targets -> targets);
          board_interests =
            (match defaults.board_interests with
             | [] -> meta.board_interests
             | interests -> interests);
          max_context_override =
            declared_or_live defaults defaults.max_context_override
              meta.max_context_override;
          sandbox_profile;
          sandbox_image =
            declared_or_live defaults defaults.sandbox_image meta.sandbox_image;
          network_mode;
          (* RFC-0405. Which runtime serves a Micro_vm guest is TOML-owned, so
             it is resolved here rather than read off durable meta, where the
             decoder leaves [None]. A keeper that declared no backend takes
             the host's, and where the host has none the boot below refuses
             rather than choosing one for it. Off the Micro_vm profile the
             field stays [None]: the TOML load already refuses the key there,
             and carrying a value no dispatch reads would be a second place
             for the answer to live. *)
          microvm_backend = microvm_backend_for_profile ~sandbox_profile defaults.microvm_backend;
          (* The guest's size is TOML-owned for the same reason, and only a
             Micro_vm keeper has a guest to size. [None] is the workspace
             default, resolved where the guest boots. *)
          microvm_memory =
            (match sandbox_profile with
             | Micro_vm -> defaults.microvm_memory
             | Docker | Remote_ssh -> None);
          microvm_cpus =
            (match sandbox_profile with
             | Micro_vm -> defaults.microvm_cpus
             | Docker | Remote_ssh -> None);
          docker_limits = docker_limits_for ~sandbox_profile defaults;
          telemetry_feedback_enabled =
            declared_or_live defaults defaults.telemetry_feedback_enabled
              meta.telemetry_feedback_enabled;
          telemetry_feedback_window_hours =
            declared_or_live defaults defaults.telemetry_feedback_window_hours
              meta.telemetry_feedback_window_hours;
          always_allow =
            declared_or_live defaults defaults.always_allow
              meta.always_allow;
          voice_always_allow =
            declared_or_live defaults defaults.voice_always_allow
              meta.voice_always_allow;
          masc_tools_enabled =
            declared_or_live defaults defaults.masc_tools_enabled
              meta.masc_tools_enabled;
        }
;;

let effective_meta_result ~base_path (meta : keeper_meta) : (keeper_meta, string) result =
  match
    Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path
      meta.name
  with
  | Error error ->
      Error
        (Printf.sprintf
           "invalid keeper profile for keeper %s: %s"
           meta.name
           (Keeper_types_profile.keeper_toml_load_error_to_string error))
  | Ok defaults -> effective_meta_of_profile_defaults defaults meta
;;

let is_operator_keeper_or_single_user keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper -> true
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper
  | Runtime_account_access.Authz_uncertain -> false
;;

(* An operator Keeper's runtime is assigned in runtime.toml
   ([[runtime.assignments]]), keyed by keeper name, and an unassigned one uses
   the default runtime. A person's Keeper is assigned in the authorization
   records and has no default. The id is opaque here; only the AGENT_CORE adapter parses it.
   The answer is the route, not the runtime it enters on: [\[runtime\].default]
   may name a declared lane, and a keeper with no assignment walks that lane's
   candidates the same way an assigned one does. *)
let runtime_route_of_keeper_name keeper_name =
  match Runtime.runtime_id_for_keeper keeper_name with
  | Some _ as assigned -> assigned
  | None ->
    if is_operator_keeper_or_single_user keeper_name
    then
      let route, _, _ = Runtime.get_default_route_and_runtimes () in
      route
    else None
;;

type missing_runtime_route =
  | Runtime_unassigned
  | Runtime_not_loaded

(* The default route is read first, so a configuration loaded between the two
   reads cannot make an operator Keeper look unassigned. *)
let runtime_route ~keeper_name =
  let default_route, _, _ = Runtime.get_default_route_and_runtimes () in
  match default_route, runtime_route_of_keeper_name keeper_name with
  | None, _ -> Error Runtime_not_loaded
  | Some _, None -> Error Runtime_unassigned
  | Some _, Some runtime_id -> Ok runtime_id
;;

let missing_runtime_route_to_string = function
  | Runtime_unassigned -> "no runtime is assigned to this Keeper"
  | Runtime_not_loaded ->
    (match Runtime_startup_state.get () with
     | Runtime_startup_state.Setup_required reason ->
       Runtime_startup_state.message reason
     | Runtime_startup_state.Not_initialized | Runtime_startup_state.Available ->
       "no runtime is loaded")
;;

let masc_tools_for ~keeper_name ~masc_tools_enabled =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper ->
    if Option.value ~default:true masc_tools_enabled
    then Keeper_masc_tools.Full
    else Keeper_masc_tools.No_tools
  | Runtime_account_access.Active_person_keeper _ -> Keeper_masc_tools.Board_reads
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper
  | Runtime_account_access.Authz_uncertain -> Keeper_masc_tools.No_tools
;;

let masc_tools (meta : keeper_meta) =
  masc_tools_for ~keeper_name:meta.name ~masc_tools_enabled:meta.masc_tools_enabled
;;

let proactive_cycle_outcome_to_string = function
  | Proactive_never_started -> "never_started"
  | Proactive_unknown -> "unknown"
  | Proactive_silent -> "silent"
  | Proactive_text_response -> "text_response"
  | Proactive_tool_use -> "tool_use"
  | Proactive_mixed_response -> "mixed_response"
  | Proactive_error -> "error"
  | Proactive_rested -> "rested"
;;

(* The inverse of [proactive_cycle_outcome_to_string] over every variant, so
   a new variant is parsed as soon as it has a label. *)
let proactive_cycle_outcome_of_string raw =
  List.find_opt
    (fun outcome -> String.equal raw (proactive_cycle_outcome_to_string outcome))
    all_of_proactive_cycle_outcome
;;

let all_proactive_cycle_outcomes = all_of_proactive_cycle_outcome

(* -- Updater helpers -- *)

let map_usage (f : usage_metrics -> usage_metrics) (m : keeper_meta) : keeper_meta =
  { m with runtime = { m.runtime with usage = f m.runtime.usage } }
;;
