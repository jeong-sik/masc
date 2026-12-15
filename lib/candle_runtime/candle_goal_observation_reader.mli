val project :
  config:Candle_config.t ->
  ledger:(Candle_ledger.view, Candle_ledger.read_error) result ->
  goal_id:string ->
  Candle_goal_observation.t
(** Project a Goal from the configuration and ledger already read for a response. *)

val read : base_path:string -> goal_id:string -> Candle_goal_observation.t
(** Observe current configuration and the ledger independently. Never repairs,
    appends, truncates, appraises, or pays. The ledger lock infrastructure may
    create a lock file and parent directory. *)
