val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Read and answer live MCP requests in a browser session with private
    mutation access to the original Keeper. No response is queued for replay. *)
