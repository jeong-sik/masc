(** Capability-Projected External Dashboard Serializer & Legacy Surface Cleanup.

    Enforces server-side data stripping before JSON leaves OCaml so external
    Dashboard spectators, shareholders, operators, directors, and farm governors
    receive strictly the fields authorized by their principal role. Also codifies
    explicit sunset redirects and purges for legacy cluttered routes. *)

type role =
  | Public_spectator
  | Shareholder_observer of { holder_id : string }
  | Keeper_operator of { corporation_id : string }
  | Corp_director of { corporation_id : string }
  | Farm_governor

type capability =
  | Cap_view_public_summary
  | Cap_view_order_book
  | Cap_view_own_portfolio
  | Cap_view_keeper_queues
  | Cap_mutate_keeper_lifecycle
  | Cap_propose_dividend_or_ipo
  | Cap_govern_constitution
  | Cap_export_world_pack

val capabilities_of_role : role -> capability list
val has_capability : role -> capability -> bool

type corp_runtime_view = {
  corporation_id : string;
  display_name : string;
  ticker : string;
  active_keepers : int;
  keeper_queue_depths : (string * int) list;
  ssh_endpoint_uris : string list;
  operator_audit_notes : string list;
}

val project_dashboard_view :
  role:role ->
  exchange:Candle_exchange.t ->
  corporations:corp_runtime_view list ->
  Yojson.Safe.t

type route_disposition =
  | Canonical_v2_surface of string
  | Deprecated_redirect of {
      legacy_path : string;
      canonical_path : string;
      sunset_note : string;
    }
  | Purged_messy_surface of {
      legacy_path : string;
      reason : string;
    }

val classify_dashboard_route : string -> route_disposition
val route_disposition_to_yojson : route_disposition -> Yojson.Safe.t
