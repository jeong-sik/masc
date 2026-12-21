(** Token-authenticated operator access to authored world configuration.
    GET [/api/v1/world/configuration/export] returns complete configuration
    documents and observed capture warnings. A person's Keeper declaration is
    left out, and [persons_keepers] names it. The response is confidential;
    it does not activate an import or copy dependency assets. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
