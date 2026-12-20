(** Onboarding catalog HTTP API-key providers and adding catalog models to
    declared HTTP providers through the host Setup surface
    ([/api/v1/setup/host-providers/*]). *)

val models : base_path:string -> Httpun.Request.t -> Http_reqd.t -> unit
(** [GET /api/v1/setup/host-providers/models/<provider_id>]: returns the
    provider's catalog display name, whether [runtime.toml] already declares
    it, its already-bound model [api_name]s, and its tool-capable catalog
    models. *)

val add :
  Mcp_server.server_state ->
  actor:string ->
  body:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [POST /api/v1/setup/host-providers/add] with exactly [provider_id],
    [secret], and [models]. Stores the API key privately, appends the provider
    and selected models inside the config write lock, and never writes the raw
    secret to logs or audit records. *)

val add_models :
  Mcp_server.server_state ->
  actor:string ->
  body:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [POST /api/v1/setup/host-providers/models] with exactly [provider_id] and
    [models]. Appends additional catalog models to an already-declared enabled
    HTTP provider without touching its credentials. *)
