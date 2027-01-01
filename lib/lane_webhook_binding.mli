(** Host-only authority and key resolution for explicitly declared connections.
    Callers must resolve again before a later effect and compare [authority_revision]
    with their durable receipt. Resolution never attaches or starts a worker. *)
type identity = Lane_webhook_config.identity = Keeper of string | Installation
type connection = private {
  run_id : string;
  installation_id : string;
  binding_id : string;
  identity : identity;
  principal_fingerprint : string;
  protocol : Lane_webhook_config.protocol;
  timestamp_tolerance_seconds : int option;
  authority_revision : string;
  configuration_revision : string;
}
type inbound
val inbound_connection : inbound -> connection
val output_id : inbound -> string
val deliver_when : inbound -> Lane_webhook_condition.t
val event_key : inbound -> Lane_webhook_event_key.t option
type outbound
val outbound_connection : outbound -> connection
val action_id : outbound -> string
val destination : outbound -> string
val identity_to_json : identity -> Yojson.Safe.t

type error = Configuration_unavailable | Binding_unavailable | Direction_mismatch
  | Operator_authority_required | Owner_mismatch | Identity_unavailable
  | Identity_unread  (** The authorization log cannot be trusted, so whose Keeper it is is not known. *)
  | Credential_unavailable | Invalid_signature | Authority_changed | Protocol_mismatch
val error_to_string : error -> string
val keeper_recipient_at_selection : string -> [ `Principal of string | `Unregistered | `Uncertain ]
(** The currently registered immutable subject a private delivery is granted
    to. A Keeper whose owner is disabled has one too: its grant is written
    under it, and reading the body checks the active [keeper_subject]. *)
val keeper_subject : string -> (string, error) result
(** Canonical authenticated Keeper principal fingerprint. Person ownership uses
    immutable User_id/Keeper_id as well as the engine name. An inactive or
    unknown Keeper has none, so it reads no retained body. A grant written
    while its owner was disabled is read once the owner is active again. *)
val resolve_inbound : config:Workspace.config -> installation_id:string -> binding_id:string -> (inbound, error) result
val retained_fork :
  config:Workspace.config -> installation_id:string -> binding_id:string ->
  authority_revision:string -> output_id:string ->
  (Lane_webhook_config.fork option, error) result
(** For an already authenticated receipt. A private line can be checked
    against the operator declaration, key and saved owner while its worker
    is starting. The check reads local state without waiting for a worker
    or the configuration pass and can run at RPC dispatch. [Ok None] means
    an ordinary line. Never returns a key or the means to authenticate new
    requests. A declaration does not grant access to the receipt. *)

type turn_input = Whole_body | Project of Lane_webhook_turn_context.t
type turn_policy =
  | Evidence_only
  | Inline of { authority_revision : string; input : turn_input }
val resolve_turn_policy : config:Workspace.config -> installation_id:string -> binding_id:string ->
  (turn_policy, error) result
(** A connection that carries no turn content needs no signing key read.
    For inline input, compare the authority revision to the retained one. *)

val resolve_inbound_authorized : config:Workspace.config -> installation_id:string -> binding_id:string ->
  expected_source_revision:Agent_core_sha256.t option -> allow_keeper:(string -> bool) ->
  ([ `Authorized of inbound | `Forbidden | `Declaration_changed ], error) result
(** Check the caller's declaration revision, when supplied, on the very
    snapshot used to resolve the binding. Verify [allow_keeper] for personal [Keeper]
    connections before reading or decoding any signing secret from disk. *)
val read_inbound_secret_for_remote_registration :
  config:Workspace.config ->
  installation_id:string ->
  binding_id:string ->
  expected_source_revision:Agent_core_sha256.t ->
  allow_keeper:(string -> bool) ->
  ([ `Authorized of inbound * string | `Forbidden | `Declaration_changed ], error) result
(** Host-only reader used solely when registering an already-provisioned
    inbound webhook on a remote provider (GitHub/Linear) over TLS. Enforces
    [expected_source_revision] CAS, [Operator_marked], [allow_keeper], and
    key validation. Callers must never log, persist, or return the secret to
    HTTP clients. *)
val resolve_outbound : config:Workspace.config -> installation_id:string -> binding_id:string -> (outbound, error) result
val find_outbound : config:Workspace.config -> run_id:string -> installation_id:string -> action_id:string ->
  (outbound Lane_addon_action_dispatch.patchbay_executor, error) result
(** Only a valid enabled installation can supply the package revision.
    Unreadable, ambiguous, disabled or foreign installations are errors. *)
val provision : mode:Lane_webhook_grant.write_mode -> config:Workspace.config -> caller:Keeper_access.caller -> keeper:string ->
  installation_id:string -> binding_id:string -> expected_source_revision:Agent_core_sha256.t -> key:string ->
  (unit, Lane_webhook_grant.error) result
(** The private owner explicitly provisions one operator-marked connection.
    Refuses a different retained installation owner; does not attach a worker. *)
val provision_installation : mode:Lane_webhook_grant.write_mode -> config:Workspace.config -> installation_id:string -> binding_id:string ->
  expected_source_revision:Agent_core_sha256.t -> key:string -> (unit, Lane_webhook_grant.error) result
(** Operator-only write of one [Installation]-identity signing key into the
    owner-private [secrets/lane-webhooks/<id>/<binding>/<secret_name>] file
    (0o600), verified against [expected_source_revision]. Refuses personal
    [Keeper] connections. *)
type credential_status =
  | Status_ready
  | Status_missing
  | Status_needs_reapproval
  | Status_invalid_key
  | Status_identity_unavailable
  | Status_operator_authority_required
  | Status_declaration_disabled
  | Status_storage_unavailable
val credential_status_to_string : credential_status -> string
val inspect_connection : base_path:string -> declaration:Lane_addon_config.declaration ->
  Lane_webhook_config.t -> credential_status
(** Read-only status of a declared webhook connection's signing credential.
    Never exposes key bytes. *)
val same_authority : connection -> connection -> (unit, error) result
(** Includes installation/run, package and worker binding revision, connection
    direction/port/destination/principal/key reference and authenticated owner. *)
val verify_mac : inbound -> message:string -> mac:string -> bool
(** Constant-time comparison with the raw HMAC-SHA256 digest (32 bytes). *)
val verify_hex_mac : inbound -> message:string -> hex:string -> bool
(** Constant-time comparison with the lowercase hex HMAC-SHA256 digest (64 chars). *)
val verify_vercel : inbound -> message:string -> hex:string -> bool
(** Verify Vercel's body signature only on an inbound [Vercel_v1] binding.
    Other protocols never fall back to Vercel's HMAC-SHA1 algorithm. *)

val verify_token : inbound -> candidate:string -> bool
(** Constant-time comparison with the resolved shared token. *)
val mac : outbound -> message:string -> string
(** Raw HMAC-SHA256 digest. Protocol adapters own authenticated framing. *)
val hex_mac : outbound -> message:string -> string
(** Lowercase hex HMAC-SHA256 digest (64 chars). *)
val bearer_headers : outbound -> ((string * string) list, error) result
(** Outbound token authentication headers for [Bearer_v1] connections only. *)
val authenticate : inbound -> body:string -> signature:string -> (unit, error) result
(** [sha256=<64 lowercase hex>] over the exact raw request body. The consumer's
    signed envelope must include its delivery ID; an unsigned ID is not identity. *)
val sign : outbound -> body:string -> (string, error) result
(** The same signature format. No key bytes are returned or serialized. *)

module For_testing : sig
  val read_secret : ownership_root:string -> path:string -> (string option, string) result
  val resolve_inbound : declaration:Lane_addon_config.declaration ->
    owner:(string option, string) result -> keeper_admitted:bool ->
    read_secret:(ownership_root:string -> path:string -> (string option, string) result) ->
    base_path:string -> binding_id:string -> (inbound, error) result
  val resolve_outbound : declaration:Lane_addon_config.declaration ->
    owner:(string option, string) result -> keeper_admitted:bool ->
    read_secret:(ownership_root:string -> path:string -> (string option, string) result) ->
    base_path:string -> binding_id:string -> (outbound, error) result
end
