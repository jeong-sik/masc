val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Signed inbound POSTs, credential-scoped receipt GETs and the admin
    activity index share the existing HTTP transports. *)
