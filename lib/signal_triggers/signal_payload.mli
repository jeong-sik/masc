(** What one signal reports: the JSON object every bridge emitter built in
    Python, [{"trigger_kind": kind, ...fields, "observed_at": time.time()}],
    kept with the text [json.dumps] wrote for it, so every protocol signs
    the same bytes for it. *)

type t

val make :
  Signal_kind.t -> (string * Yojson.Safe.t) list -> observed_at:Signal_time.t ->
  (t, Signal_json.unwritable) result
(** The object with [trigger_kind] first, the fields in their order, then
    [observed_at]. Refused when {!Signal_json.to_string} refuses it: an
    [`Intlit] that is not a Python int's text, a NaN or infinite float, a
    string that is not UTF-8, or a key named twice, [trigger_kind] and
    [observed_at] among the fields included. (Python's
    [{"trigger_kind": kind, **fields, ...}] let a field replace them.) *)

val kind : t -> Signal_kind.t
val fields : t -> (string * Yojson.Safe.t) list
val observed_at : t -> Signal_time.t

val text : t -> string
(** [json.dumps(payload, separators=(",", ":"), allow_nan=False)], ASCII
    only. *)
