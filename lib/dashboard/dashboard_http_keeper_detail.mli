(** Dashboard_http_keeper_detail — the keeper metrics window as the dashboard
    JSON. *)

val window_json :
  series_points:int ->
  Keeper_metrics_window.t ->
  Yojson.Safe.t list * Yojson.Safe.t
(** [window_json ~series_points window] returns the per-turn series and the
    window summary. [series_points] is the line count the caller asked the
    store for. *)

val compute_metrics_window :
  parsed_metrics:Yojson.Safe.t list ->
  series_points:int ->
  Yojson.Safe.t list * Yojson.Safe.t
(** [window_json] of {!Keeper_metrics_window.of_rows} [parsed_metrics]. *)
