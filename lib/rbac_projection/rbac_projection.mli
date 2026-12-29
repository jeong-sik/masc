(** Corporation views limited to the principal's authorized fields.
    An observation requires a source independent of market activity. *)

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

type operations = {
  active_keepers : int;
  keeper_queue_depths : (string * int) list;
  ssh_endpoint_uris : string list;
  operator_audit_notes : string list;
}

type corp_runtime_view = {
  corporation_id : string;
  display_name : string option;
  ticker : string;
  operations : operations option;
}
(** [operations = None] means no observation of this corporation's
    Keepers. An observed empty queue and a measured zero stay distinct.
    The ticker retains the case of the instrument in the exchange. *)

val project_dashboard_view :
  role:role ->
  exchange:Candle_exchange.t ->
  corporations:corp_runtime_view list ->
  Yojson.Safe.t
