(** Input transitions commit to the configured checkpoint sink or owning
    journal before becoming visible. Without either they remain in memory.
    The Agent lock serializes the exact owner check, sink and mutation. A sink
    must not re-enter the same Agent's mutating or checkpoint APIs.
    A clone taken by the sink sees the complete pre-save continuation. *)

val install :
  Agent_types.t -> Agent_input_request.pending -> (unit, Error.t) result

(** Accept this turn's optional hook message. A current wait and its
    observation commit together. If a reply already cleared the wait, append
    the hook output after that reply. A new owner stops preparation. *)
val accept :
  Agent_types.t -> Agent_input_request.pending option -> message:Types.message option ->
  (unit, Error.t) result

val respond :
  Agent_types.t -> Agent_input_request.pending ->
  message:(Agent_input_request.pending -> Types.message) ->
  (unit, Agent_types.input_response_error) result
(** Build the response observation from the canonical owned question, then save
    the candidate messages and consumed wait together before updating the Agent. *)
