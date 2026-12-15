(** A Keeper owner's explicit approval of one operator-declared connection.
    Key and approval are one private atomic record, addressed by the immutable
    authorization principal rather than a reusable engine name. *)
type error = Permission_denied | Declaration_changed | Connection_denied | Invalid_key of string | Storage_unavailable
val error_to_string : error -> string
type grant_status =
  | Grant_ready
  | Grant_missing
  | Grant_needs_reapproval
  | Grant_invalid_key
  | Grant_identity_unavailable
  | Grant_storage_unavailable
val inspect : base_path:string -> declaration:Lane_addon_config.declaration ->
  connection:Lane_webhook_config.t -> grant_status
(** Read-only status of a personal Keeper webhook approval. Never returns key bytes. *)
val ensure_parent_directory : string -> (unit, error) result
(** Ensure a workspace parent directory outside the private secrets root (such
    as [.masc]) exists as a directory without enforcing the secrets-only
    [0o022] permission mask. *)
val ensure_directory : string -> (unit, error) result
(** Ensure an owner-only, non-group/world-writable directory exists (0o700 on create). *)
val principal_json : string -> (Yojson.Safe.t, string) result
val keeper_recipient_at_selection : string -> [ `Principal of string | `Unregistered | `Uncertain ]
(** The currently registered immutable subject a private delivery is granted
    to. A Keeper whose owner is disabled has one too: its grant is written
    under it, and reading the body checks the active [keeper_subject]. *)
val keeper_subject : string -> (string, string) result
val subject_in : state:Authz_state.t -> string -> string option
(** Resolve a Keeper already authorized by a reader, using the very same
    snapshot for its identity. [None] if the name has no registered owner. *)
val decode_key : Lane_webhook_config.protocol -> string -> (string, string) result
val approval_revision : Lane_addon_config.declaration -> Lane_webhook_config.t -> string
val provision : config:Workspace.config -> caller:Keeper_access.caller -> keeper:string ->
  declaration:Lane_addon_config.declaration -> binding_id:string -> expected_source_revision:string ->
  key:string -> (unit, error) result
(** Caller must hold Private_mutate on this canonical Keeper. The host must
    first refuse any other retained installation owner. No worker is started. *)
val read : base_path:string -> subject:string -> declaration:Lane_addon_config.declaration ->
  connection:Lane_webhook_config.t -> (string, string) result
(** Serialized key only after matching current principal and exact approval. *)
val authorize_declaration : base_path:string -> Lane_addon_config.declaration -> (unit, string) result
(** Every personal connection needs its own owner's matching durable approval. *)
