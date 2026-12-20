
(** Tool_catalog — Visibility metadata for MCP tools.

    Central registry for tool access control:
    - Visibility: Default (public) vs Hidden (internal-only)
    - Implementation status: every registered tool is Real *)

(** {1 Types} *)

type visibility = Tool_catalog_entries.visibility = Default | Hidden
type metadata = Tool_catalog_entries.metadata = {
  visibility : visibility;
  reason : string option;
  allow_direct_call_when_hidden : bool;
  readonly : bool option;
  mcp_context_required : bool option;
  idempotent : bool option;
  required_permission : Masc_domain.permission;
}

type execution_policy_axis =
  | Read_only
  | Mcp_context_required
  | Idempotent

val execution_policy_axes : execution_policy_axis list
val declared : metadata -> execution_policy_axis -> bool option
(** Preserve the distinction between denial and missing metadata. *)

type execution_policy = {
  is_read_only : bool;
  is_idempotent : bool;
  mcp_context_required : bool;
}

type execution_policy_error =
  | Missing_execution_policy of
      { tool_name : string
      ; missing_axes : execution_policy_axis list
      }

(** {1 Configuration} *)

val default_metadata : required_permission:Masc_domain.permission -> metadata

(** {1 Public tool surface} *)

val is_public_mcp : string -> bool
(** Exact membership check against the public surface. *)

(** {1 Metadata lookup} *)

val metadata : string -> metadata
val metadata_at : Tool_dispatch.Snapshot.t -> string -> metadata
val visible_at : Tool_dispatch.Snapshot.t -> string -> bool
(** Read visibility from the same publication as the selected routes. *)

val execution_policy_of_metadata :
  tool_name:string -> metadata -> (execution_policy, execution_policy_error) result
val execution_policy_error_to_string : execution_policy_error -> string
val is_visible : ?include_hidden:bool -> string -> bool
val allow_direct_call : string -> bool

(** {1 String conversions} *)

val visibility_to_string : visibility -> string
(** {1 JSON metadata} *)

val metadata_to_fields : string -> (string * Yojson.Safe.t) list
(** Full metadata as JSON key-value pairs. *)

val inventory_metadata_to_fields : Tool_dispatch.Snapshot.t -> string -> (string * Yojson.Safe.t) list
(** Catalog metadata for inventory rows, including [direct_call_allowed].
    Unclassified names have no catalog permission, visibility or direct-call
    answer to report. *)

val registered_metadata : string -> metadata option
(** Explicit or published metadata, before discovery fallback. *)

val known_names : unit -> string list
(** Every tool name this catalog carries metadata for, sorted and deduplicated.

    The schema lists elsewhere are not this set. A tool can have a catalog
    policy and keep its schema outside [Config]'s front door, and a contract
    test that walks the schema lists never reaches it — which is how the
    Hidden-with-direct-calls-denied branch went unexercised. *)

val explicit_metadata : (string * metadata) list
(** Explicitly configured tool metadata entries (for test verification). *)

val keeper_column : string -> Keeper_access_scope.column option
(** The Keeper slot of a catalog row (RFC keeper-events-reach-their-readers
    D7): how the tool touches Keepers. [None] for a name the catalog has no
    row for, a tool registered only at runtime or by a test included. *)

module For_testing : sig
  val register_metadata : string -> metadata -> unit
  (** Install an arbitrary fixture entry, bypassing the production catalog
      ownership check. Production registration uses [Tool_spec.register]. *)
end
