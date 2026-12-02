(** HTTP routes for the Mega-Corporation Decision Farm:
    - [GET /api/v2/corporation-farm/snapshot] — capability-projected Corporate
      Simulation Exchange & Fleet snapshot via {!Rbac_projection}.
    - [GET /api/v2/corporation-farm/receipts?request_id=X] — idempotency receipt
      lookup ([absent | committed]) for uncertain client retries.
    - [POST /api/v2/corporation-farm/rpc] — idempotent ([request_id]),
      SHA-256-enveloped append-only event-sourced RPC gateway for
      {!Candle_exchange_mcp} corporate tools ([masc_corp_*]) over a simulation
      ledger strictly disjoint from [candle-ledger.jsonl].
    - [GET /api/v2/world-pack/export] — secret-excluding SHA-256 {!World_pack}
      bundle export.
    - [POST /api/v2/world-pack/import] — dry-run SHA-256 integrity verification
      receipt (mutates zero workspace files). *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
