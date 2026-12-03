(** Private ledger-backed gift windows for the Keeper named in the URL.
    The dispatcher checks Keeper private-read access before serving the
    collection, a selected receipt, or its PNG. *)

type target
val route : string -> target option
val keeper : target -> string
val handle_get : Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> target -> unit
