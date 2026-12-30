(** The keys a keeper.toml may hold, and what each holds.

    The profile parser refuses any other key, and the settings schema gives
    each of these a row or says why it has none. The one exception is
    [\[keeper.tools.mcp_servers\]], whose keys are server names the operator
    chooses. *)

type t =
  | Name
  | Group
  | Activation_mode
  | Instructions
  | Mention_targets
  | Board_interests
  | Max_context_override
  | Sandbox_profile
  | Network_mode
  | Sandbox_image
  | Docker_memory
  | Docker_pids_limit
  | Docker_nofile_limit
  | Docker_tmpfs_size
  | Microvm_backend
  | Microvm_memory
  | Microvm_cpus
  | Remote_endpoint
  | Observation_run
  | Always_allow
  | Tools_native
  | Tools_masc_enabled
  | Tools_allow
      (** Built-in tools this Keeper gets, by model-visible name. Absent
          admits all model-visible descriptors; explicit [\[\]] admits none. *)
  | Tools_deny
      (** Built-in tools this Keeper does not get, by model-visible name. *)
  | Tools_attached_allow
  | Tools_attached_loading
      (** How attached-service schemas load on a turn ([deferred] | [eager]). *)
  | Tools_mac_apps
      (** [true] lets this Keeper see and use the apps of the Mac that masc runs
          on. Only its tools and Skills need it: the [mac-apps] Add-on itself is
          there for every Keeper that gets the switch
          ([world.tools.callers = "keeper_with_mac_apps"]). *)
  | Skills_names
  | Voice_always_allow
  | Telemetry_feedback_enabled
  | Telemetry_feedback_window_hours
  | Meter
      (** [true] puts the meter line on every Agent Core request of a turn
          (docs/rfc/RFC-keeper-sees-a-meter-each-step.md). *)
  | Owned_by_person
      (** Not in the profile: the log says who owns a Keeper. The server writes
          it in a person's definition, and only the first boot reads it
          ({!Person_keeper_declaration.written_for_a_person}). *)

val all : t list
(** In the order the settings screen lists them. *)

type kind =
  | String
  | Bool
  | Int
  | String_array

val kind : t -> kind

val reload_scope : t -> Shared_types.Config_reload_scope.t
(** When a saved value takes effect. The settings screen says it beside the key,
    and the answer to a save says it of the keys that were written. *)

val table_and_key : t -> string * string
(** The table the key sits in and its name there: [("keeper.tools", "deny")]. *)

val full_name : t -> string
(** The dotted name, table included: ["keeper.tools.deny"]. *)

val of_full_name : string -> t option
