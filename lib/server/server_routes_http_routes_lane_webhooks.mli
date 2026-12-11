val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** The existing HTTP transports serve signed inbound POSTs and
    credential-scoped receipt GETs. This registration opens no listener. *)
