(** Token usage of an OpenAI Responses response object. The streamed and the
    whole answer read it here. *)

(** What the object reports. [None] without a usage object; a count it does not
    state is [None] in turn. *)
val reported : Yojson.Safe.t -> Types.delta_usage option

(** The flat counters, with 0 for a count that was not reported. *)
val counted : Types.delta_usage -> Types.api_usage
