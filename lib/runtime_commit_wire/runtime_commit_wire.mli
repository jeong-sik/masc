(** The server and terminal share the runtime.toml revision, commit,
    durability and lock-warning contracts without linking the runtime
    registry, filesystem or process-wide configuration state. *)

type config_source_revision = private Config_source_revision of Agent_core_sha256.t

type config_commit_order = private Config_commit_order of int64

type config_durability =
  | Durable
  | Durability_unconfirmed of { detail : string }

type config_lock_warning =
  | Config_lock_release_unconfirmed of string

val config_source_revision_to_string : config_source_revision -> string

val config_source_revision_of_hex :
  string -> (config_source_revision, Agent_core_sha256.hex_error) result
(** Reads a revision as {!config_source_revision_to_string} writes it. *)

val equal_config_source_revision : config_source_revision -> config_source_revision -> bool

val config_commit_order_to_string : config_commit_order -> string

val compare_config_commit_order : config_commit_order -> config_commit_order -> int

val config_source_revision_of_text : string -> config_source_revision
(** Pure identity of the source text, independent of its storage path. *)

val next_config_commit_order : config_commit_order option -> config_commit_order
(** The first order is one. The publisher owns the counter and its lock. *)

val config_lock_warning_code : config_lock_warning -> string
(** The [code] the wire names the warning by. *)

val config_lock_warning_to_yojson : config_lock_warning -> Yojson.Safe.t

val config_lock_warning_of_yojson : Yojson.Safe.t -> (config_lock_warning, string) result
(** Reads what {!config_lock_warning_to_yojson} writes; an unknown code or a
    blank detail is an error. *)

(** The [commit] object of the server's answer to a runtime.toml save: the
    commit's identity, durability and lock warnings, without the
    configuration text. *)
module Commit : sig
  type t = private
    { source_revision : config_source_revision
    ; order : config_commit_order
    ; durability : config_durability
    ; lock_warnings : config_lock_warning list
    }

  val make :
    source_revision:config_source_revision ->
    order:config_commit_order ->
    durability:config_durability ->
    lock_warnings:config_lock_warning list -> t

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

(** The setup route does not disclose secret paths, configuration text,
    or filesystem diagnostics. Saving a key does not verify the account. *)
module Credential : sig
  type t = private
    { source_revision : config_source_revision
    ; order : config_commit_order
    ; durability_unconfirmed : bool
    ; lock_release_unconfirmed : bool
    }

  val to_yojson :
    provider_id:string -> expected_source_revision:config_source_revision ->
    Commit.t -> Yojson.Safe.t

  val of_yojson :
    provider_id:string -> expected_source_revision:string ->
    Yojson.Safe.t -> (t, string) result
  (** Fail if the reply is for another account or an older edit. The
      private key file gets a fresh path on every replacement. *)
end
