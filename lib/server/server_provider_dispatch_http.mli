(** Workspace operator API for cooperating senders of physical provider requests. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
