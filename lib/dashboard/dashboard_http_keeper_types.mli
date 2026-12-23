(** Small JSON builders the Keeper configuration snapshot renders with. *)

val live_keeper_runtime_id_result :
  string -> (string, [ `Unresolved of string ]) result
(** [Ok] carries the trimmed runtime id; a blank input is
    [Error (`Unresolved raw)], which the caller surfaces as JSON [null]
    on the canonical field. *)

val prompt_block_json : string -> Yojson.Safe.t
(** Pure: resolve a prompt key and emit the dashboard JSON record. *)

val tokens_per_sec_json :
  tokens:int -> latency_ms:int -> Yojson.Safe.t
(** Pure: tokens-per-second JSON value; [`Null] when inputs are
    non-positive. *)

val last_latency_ms_json : int -> Yojson.Safe.t
(** Pure: latency JSON value; [`Null] when input is non-positive. *)

val decision_tail_max_bytes : int
(** Maximum bytes one dashboard read takes from a Keeper's active decision log. *)
