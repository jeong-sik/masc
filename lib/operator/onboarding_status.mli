(** Read-only first-run observations, shared by the CLI and operator HTTP UI.
    Declaration, verification and execution are separate facts. Inspecting this
    document never starts a model, creates a workspace, or changes configuration. *)
type action = Choose_workspace | Initialize_workspace | Configure_models
  | Configure_sandbox | Create_first_keeper | Inspect_configuration

type condition = Satisfied | Needs_setup | Needs_verification | Invalid

type check_id =
  | Workspace
  | Runtime_configuration
  | Model_connection
  | Sandbox
  | Keeper_persistence
  | Auth_config_refused
      (** [config.json] of the workspace does not decode
          ({!Authz_boot_mode_read.check_config}). It is the one
          check of such a workspace beside [Workspace], and it is [Invalid] with
          the sentence a boot refuses with
          ({!Authz_boot_mode.refusal_to_string}): no server boots there, so
          nothing a server runs on is read. *)
  | Person_account_homes
      (** A workspace keeps files that persons left under [.masc/accounts]
          ({!Runtime_account_home_layout.persons_remain}). The check is there
          only then: [Needs_setup] with the sentence of
          {!Runtime_account_access.person_homes_notice}, which names the
          model turns the server refuses and what opens them again, or
          [Needs_verification] when the directory could not be read. A
          workspace without such files has no such check. *)

(** Whether an [Invalid] check keeps the workspace's existing history from opening.
    [Required_to_open]: the workspace, a loadable runtime.toml, Keeper
    metadata the boot admits, and a [config.json] that decodes. [Advisory] checks —
    the default model's connection, this computer's sandbox, and runtime roots
    of persons — are reported but never send the operator back into setup. *)
type role = Required_to_open | Advisory

(** What a bare [masc] does with this observation: open the workspace's
    persisted Keeper history; check the saved model and then open the Patchbay
    to create the first Keeper ([Verify_then_patchbay]); walk the setup
    journey; or stop before initializing anything because no boot runs a
    server on its [config.json] ([Refused_by_boot]). *)
type opening = Open_existing_history | Verify_then_patchbay | Needs_journey | Refused_by_boot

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

    This computer's sandbox is probed through [run]: the host's
    {!Sandbox_readiness.system_runner} in the CLI, a fixture in tests. The
    probe issues read-only commands only: host detection, then the
    {!Sandbox_readiness.host_candidates} in order (inventory and, for Apple
    Container, Rosetta and kernel settings) until one is ready. No Keeper file
    is read. A workspace whose [config.json] the boot refuses
    ([Auth_config_refused]) issues none. *)
val inspect : run:Sandbox_readiness.runner -> base_path:string option -> t

(** How the doctor reports one probed sandbox backend. [Service_ready] is
    [Needs_verification]: the service answered and no guest was booted. Every
    other state is [Needs_setup] carrying the probe's reason, so a backend
    that cannot be used now is never read as one that merely was not verified. *)
val sandbox_check_of_entry : Sandbox_readiness.entry -> check

(** The wire name of a check, as serialized in [id]. *)
val check_id_name : check_id -> string

val role : check_id -> role

(** [Open_existing_history] needs [workspace], [runtime_configuration] and
    [keeper_persistence] Satisfied, and no [Required_to_open] check Invalid. It is a statement about readable
    history, never about a running Keeper, model or sandbox.
    [Verify_then_patchbay] is the same workspace with no Keeper history yet:
    the journey checks the saved model, then opens the Patchbay. No record
    says the model was checked, because a record could not say that the model
    works now: each opening checks again until a Keeper leaves history.
    [Refused_by_boot] is a workspace that holds an [Auth_config_refused]
    check, whatever else it holds. *)
val opening : t -> opening
val to_json : t -> Yojson.Safe.t
val to_text : t -> string
