val project :
  config:Candle_config.t ->
  ledger:(Candle_ledger.view, Candle_ledger.read_error) result ->
  goal_id:string ->
  Candle_goal_observation.t
(** Project a Goal from the configuration and ledger already read for a response. *)
