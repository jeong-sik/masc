(** The operator actions that [attention] calls for. Each one carries the
    payload its action takes, so it can be sent as it stands. *)
val composite_recommended_actions_json :
  keeper_name:string ->
  attention:Server_dashboard_http_composite_claims.composite_runtime_attention ->
  [> `List of Yojson.Safe.t list ]
