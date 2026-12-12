(** A Keeper owner's explicit approval of one operator-declared connection.
    Key and approval are one private atomic record, addressed by the immutable
    authorization principal rather than a reusable engine name. *)
type error = Permission_denied | Declaration_changed | Connection_denied | Storage_unavailable
val error_to_string : error -> string
val principal_json : string -> (Yojson.Safe.t, string) result
val keeper_recipient_at_selection : string -> [ `Principal of string | `Unregistered | `Uncertain ]
(** The currently registered immutable subject for freezing a private delivery.
    A disabled owner's subject can remain bound while publication waits for
    the separate active [keeper_subject] check. *)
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
