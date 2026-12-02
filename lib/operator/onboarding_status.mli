(** Read-only first-run observations, shared by the CLI and operator HTTP UI.
    Declaration, verification and execution are separate facts. Inspecting this
    document never starts a model, creates a workspace, or changes configuration. *)
type action = Choose_workspace | Initialize_workspace | Configure_models
  | Configure_sandbox | Start_imp | Inspect_configuration

type condition = Satisfied | Needs_setup | Needs_verification | Invalid

type check_id =
  | Workspace
  | Runtime_configuration
  | Model_connection
  | Keeper_declaration
  | Sandbox
  | Keeper_persistence
  | Unknown_account_mode
      (** [config.json] of the workspace holds an [account_mode] the boot
          does not know ({!Authz_boot_mode_read.check_config}). It is the one
          check of such a workspace beside [Workspace], and it is [Invalid] with
          the sentence a boot refuses with
          ({!Authz_boot_mode.refusal_to_string}): no server boots there, so
          nothing a server runs on is read. *)
  | Person_account_homes
      (** A workspace keeps [.masc/accounts], the runtime roots of persons
          ({!Runtime_account_home_layout.persons_remain}). The check is there
          only then: [Needs_setup] with the sentence of
          {!Runtime_account_access.person_homes_notice}, which names the
          model turns the server refuses and what opens them again, or
          [Needs_verification] when the directory could not be read. A
          workspace without the directory has no such check. *)

(** Whether an [Invalid] check keeps the workspace's existing history from opening.
    [Required_to_open]: the workspace, a loadable runtime.toml, Keeper
    metadata the boot admits, and a valid [account_mode]. [Advisory] checks —
    imp's model binding, declaration and sandbox, and runtime roots of persons —
    are reported but never send the operator back into setup. *)
type role = Required_to_open | Advisory

(** What a bare [masc] does with this observation: open the workspace's
    persisted Keeper history, walk the setup journey, or stop before
    initializing anything because the config holds an account mode on which no
    boot runs a server ([Refused_by_boot]). *)
type opening = Open_existing_history | Needs_journey | Refused_by_boot

type check =
  { id : check_id
  ; condition : condition
  ; message : string
  ; actions : action list
  }

type t =
  { base_path : string option
  ; checks : check list
  ; selected_runtime : string option
  ; selected_model : string option
  }

(** [keeper_persistence] is Satisfied when the workspace holds Keeper
    metadata, whichever Keepers they are, and every file passes the check the
    server's boot reconcile applies. No metadata is Needs_setup; any file that
    fails it is Invalid, because the server refuses to boot on it. Persistence
    does not establish model, sandbox or running health.

    The declared sandbox backend is probed through [run]: the host's
    {!Sandbox_readiness.system_runner} in the CLI, a fixture in tests. The
    probe issues read-only commands only (host detection, then the
    backend's inventory and, for Apple Container, Rosetta and kernel settings),
    at most seven per inspection. A workspace with no readable imp declaration
    issues none, and neither does one that holds an account mode the boot does
    not know ([Unknown_account_mode]). *)
val inspect : run:Sandbox_readiness.runner -> base_path:string option -> t

(** How the doctor reports one probed sandbox backend. [Service_ready] is
    [Needs_verification]: the service answered and no guest was booted.
    [Missing_prerequisite], [Unsupported_host], [Unsupported_capability] and
    [Probe_failed] are [Needs_setup] carrying the probe's reason, so a backend
    that cannot be used now is never read as one that merely was not verified.
    [Needs_configuration] is [Needs_verification]: it is raised for remote SSH,
    which the probe cannot observe, and the declaration already names the
    endpoint the probe's reason asks for, so that reason is not shown and the
    message says the server verifies the declared endpoint. *)
val sandbox_check_of_entry : Sandbox_readiness.entry -> check

(** The wire name of a check, as serialized in [id]. *)
val check_id_name : check_id -> string

val role : check_id -> role

(** [Open_existing_history] needs [workspace], [runtime_configuration] and
    [keeper_persistence] Satisfied, and no [Required_to_open] check Invalid. It is a statement about readable
    history, never about a running Keeper, model or sandbox.
    [Refused_by_boot] is a workspace that holds an [Unknown_account_mode]
    check, whatever else it holds. *)
val opening : t -> opening
val to_json : t -> Yojson.Safe.t
val to_text : t -> string
