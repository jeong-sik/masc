(** HTTP routes for the Mega-Corporation Decision Farm:
    - [GET /api/v2/corporation-farm/snapshot] — capability-projected Corporate
      Exchange & Fleet snapshot via {!Rbac_projection}.
    - [POST /api/v2/corporation-farm/rpc] — append-only event-sourced RPC
      gateway for {!Candle_exchange_mcp} corporate tools ([masc_corp_*]).
    - [GET /api/v2/world-pack/export] — SHA-256 content-addressed {!World_pack}
      bundle export.
    - [POST /api/v2/world-pack/import] — SHA-256 integrity-verified {!World_pack}
      bundle validation receipt. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
