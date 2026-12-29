(** What a tool execution row of the activity log
    ([Activity_event_kind.Tool_execution]) may show to every signed-in reader.

    The words of a call are its arguments, its result and its error, and nothing
    in the row says who may read them. The writers leave them out. The log still
    holds rows from before they did, so a read that judges no reader asks here. *)

val outcome_fields : Tool_measurement.disposition -> (string * Yojson.Safe.t) list
val outcome_tag : Tool_measurement.disposition -> string

val is_call_metadata : string * Yojson.Safe.t -> bool
(** Whether a field of the row's payload is known to hold no text of the call's
    request, result or error. *)

val without_words : Activity_graph.event -> Activity_graph.event
(** A tool execution row with only those fields in its payload. The call is still
    there: the tool, whether it succeeded, how long it took and its ids. *)
