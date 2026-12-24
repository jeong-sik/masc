(** Server_routes_http_routes_runtime_config — HTTP routes that edit runtime.toml
    as text. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

module For_testing : sig
  val handle_runtime_config_raw_post :
    Mcp_server.server_state ->
    string ->
    Httpun.Request.t ->
    Http_reqd.t ->
    string ->
    unit
  (** The raw-source POST after authentication, including its revision guard. *)

  val handle_tui_preference_post :
    Mcp_server.server_state ->
    string ->
    Httpun.Request.t ->
    Http_reqd.t ->
    string ->
    unit
  (** The [tui] table POST after authentication: one parsed change, written
      through Runtime's config commit (RFC-0482 §3.1). *)

  val handle_tui_preferences_get :
    Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
  (** The [tui] table GET after authentication: the settings only. *)
end
