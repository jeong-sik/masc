type config_source_revision = Runtime_commit_wire.config_source_revision =
  private Config_source_revision of Agent_core_sha256.t

type config_commit_order = Runtime_commit_wire.config_commit_order =
  private Config_commit_order of int64

type config_observation = private
  { path : string
  ; source_text : string
  ; source_revision : config_source_revision
  }

type config_edit_error =
  | Config_source_conflict of config_observation
  | Config_edit_failed of string

type config_durability = Runtime_commit_wire.config_durability =
  | Durable
  | Durability_unconfirmed of { detail : string }

type config_commit_error =
  | Config_commit_refused of string
  | Config_commit_write_failed of Fs_compat.atomic_replace_failure
(** A refusal happens before replacement; a write failure here also precedes
    rename. A visible replacement returns a receipt, including uncertain durability. *)

(** What a config commit did to the exact-output registry. *)
type exact_output_registry_application =
  | Exact_output_registry_replaced
      (** A registry built from the committed text was published with the
          write. *)
  | Exact_output_registry_unpublished of { reason : string option }
      (** None is published. [reason] is why the server cannot build one from
          the committed text, now or at its next boot. [None] leaves nothing to
          say: the text has no internal job, or this process runs none. *)
  | Exact_output_registry_kept of
      { reason : Runtime_exact_output_registry.publication_error }
      (** The committed text does not rebuild the registry and neither did
          the file it replaced, so the fault predates the commit. The
          published registry stays as it was and no longer describes the
          file, and the file on disk publishes no registry at the next boot.
          {!exact_output_registry_stale} records it for health until a
          commit replaces the registry. *)

(** The registry a config commit kept because neither the committed text nor
    the file it replaced rebuilds one. It keeps serving, but the file on disk
    publishes no registry at the next boot. *)
type exact_output_registry_stale =
  { stale_reason : Runtime_exact_output_registry.publication_error
  ; stale_since_commit : config_commit_order
        (** The first commit that kept it; later kept commits do not move it. *)
  }

type config_commit_receipt = private
  { observation : config_observation
  ; durability : config_durability
  ; order : config_commit_order
  ; lock_warnings : config_lock_warning list
  ; exact_output_registry : exact_output_registry_application
  }

and config_lock_warning = Runtime_commit_wire.config_lock_warning =
  | Config_lock_release_unconfirmed of string

type keeper_assignment_state =
  | Assignment_missing
  | Assignment_present of string

type keeper_assignment_revision =
  | Runtime_config_missing
  | Runtime_config_present of
      { source_revision : config_source_revision
      ; assignment : keeper_assignment_state
      }

type keeper_assignment_write =
  | Assignment_unchanged of keeper_assignment_revision
  | Assignment_committed of
      { receipt : config_commit_receipt
      ; revision : keeper_assignment_revision
      }

(** What a Keeper's removal did with the SSH endpoint its declaration named. *)
type keeper_endpoint_removal =
  | Keeper_endpoint_not_named  (** The caller named no endpoint. *)
  | Keeper_endpoint_undeclared of string
      (** The registry has no such name, or there is no runtime.toml: a
          repeated removal finds the endpoint already gone. *)
  | Keeper_endpoint_removed of string
      (** The endpoint's [\[exec.ssh.endpoints.<name>\]] table went in the
          same source commit. *)
  | Keeper_endpoint_kept of
      { endpoint : string
      ; reason : Runtime_config_text.own_endpoint_kept
      }
  | Keeper_endpoint_not_released of
      { endpoint : string
      ; detail : string
      }
      (** The entry could leave, and [release_endpoint] answered [Error]
          with this text. The entry stays in the registry. *)

type keeper_removal =
  { assignment_write : keeper_assignment_write
  ; endpoint_removal : keeper_endpoint_removal
  }

val config_source_revision_to_string : config_source_revision -> string

val config_source_revision_of_hex :
  string -> (config_source_revision, Agent_core_sha256.hex_error) result
(** Reads a revision as {!config_source_revision_to_string} writes it. *)

val equal_config_source_revision : config_source_revision -> config_source_revision -> bool

val config_commit_order_to_string : config_commit_order -> string

val compare_config_commit_order : config_commit_order -> config_commit_order -> int

val committed_receipt :
  observation:config_observation ->
  durability:config_durability ->
  exact_output_registry:exact_output_registry_application ->
  config_commit_receipt
(** The receipt of a commit that just became visible, with the next number of
    this process's commits. Ask it once per commit, under the file's lock. *)

val attach_lock_warnings :
  config_lock_warning list ->
  config_commit_receipt ->
  config_commit_receipt
(** Attach the owning lock's observed release warnings to its completed commit. *)

val config_lock_warning_code : config_lock_warning -> string
(** The [code] the wire names the warning by. *)

val config_lock_warning_to_yojson : config_lock_warning -> Yojson.Safe.t

val config_lock_warning_of_yojson : Yojson.Safe.t -> (config_lock_warning, string) result
(** Reads what {!config_lock_warning_to_yojson} writes; an unknown code or a
    blank detail is an error. *)

(** The [commit] object of the server's answer to a runtime.toml save: the
    commit's identity, durability and lock warnings, without the
    configuration text. *)
module Config_commit_wire : sig
  type t = Runtime_commit_wire.Commit.t = private
    { source_revision : config_source_revision
    ; order : config_commit_order
    ; durability : config_durability
    ; lock_warnings : config_lock_warning list
    }

  val of_receipt : config_commit_receipt -> t

  val attach_lock_warnings : config_lock_warning list -> t -> t
  (** Appends the warnings the lock reported after the commit returned. *)

  val to_yojson : t -> Yojson.Safe.t

  val of_yojson : Yojson.Safe.t -> (t, string) result
  (** Reads exactly what {!to_yojson} writes. A missing, repeated or unknown
      field, a revision that is not lowercase SHA-256 hex, an order that is
      not a positive decimal int64, a durable commit with a detail, an
      unconfirmed one with a blank detail, or a warning {!config_lock_warning_of_yojson}
      refuses is an error. *)
end

val config_commit_receipt_to_yojson : config_commit_receipt -> Yojson.Safe.t
(** [Config_commit_wire.(to_yojson (of_receipt receipt))]. Unconfirmed
    durability retains its original detail. *)

val exact_output_registry_application_to_yojson :
  exact_output_registry_application -> Yojson.Safe.t
(** Registry application is independent of the file's commit/durability. *)

val keeper_assignment_revision_to_yojson : keeper_assignment_revision -> Yojson.Safe.t

val keeper_assignment_revision_of_yojson :
  Yojson.Safe.t -> (keeper_assignment_revision, string) result

val config_source_revision_of_text : string -> config_source_revision
(** Pure identity of the source text, independent of its storage path. *)

val config_observation : path:string -> string -> config_observation
(** Pure source identity used inside callers' locked config edits. *)

val startup_degradation_to_yojson :
  exact_slots:Runtime_config_error.exact_slot_degradation ->
  exact_registry_stale:exact_output_registry_stale option ->
  passed_over:Runtime_config_error.order_refusal list ->
  accounts:Runtime_account_admission.at_fault list -> Yojson.Safe.t
