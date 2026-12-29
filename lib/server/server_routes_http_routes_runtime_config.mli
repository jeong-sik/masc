(** Server_routes_http_routes_runtime_config — HTTP routes that edit runtime.toml
    as text. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
