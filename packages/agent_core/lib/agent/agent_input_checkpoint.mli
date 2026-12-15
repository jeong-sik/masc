(** Input transitions commit to the configured checkpoint sink or owning
    journal before becoming visible. Without either they remain in memory.
    The Agent lock serializes the exact owner check, sink and mutation. A sink
    must not re-enter the same Agent's mutating or checkpoint APIs.
    A clone taken by the sink sees the complete pre-save continuation. *)

val install :
  Agent_types.t -> Agent_input_request.pending -> (unit, Error.t) result

type acceptance = Accepted | Replaced

(** Accept this turn's optional hook message. A current wait and its
    observation commit together. [Replaced] leaves a newer owner untouched
    and suppresses the stale observation. *)
val accept :
  Agent_types.t -> Agent_input_request.pending option -> message:Types.message option ->
  (acceptance, Error.t) result

val respond :
  Agent_types.t -> Agent_input_request.pending ->
  message:(Agent_input_request.pending -> Types.message) ->
  (unit, Agent_types.input_response_error) result
(** Build the response observation from the canonical owned question, then save
    the candidate messages and consumed wait together before updating the Agent. *)
