val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Read and answer live MCP requests in a browser session with private
    mutation access to the original Keeper. The 200 receipt identifies the recorded
    stop, resume or ordered form actions. It contains no submitted values
    and makes no claim about the remote tool. No response is queued for replay. *)
