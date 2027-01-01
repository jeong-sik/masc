(** A matching receipt confirms a write. [Refused] requires the server to
    prove it rejected the input or policy before the effect. For a tool failure with an uncertain outcome, keep
    its explanation for redaction and display. *)
type 'a outcome = Recorded of 'a | Refused of string | Unconfirmed of string

val without_failure : Yojson.Safe.t -> (unit, string) result

val decode :
  tool:string ->
  verify:(data:Yojson.Safe.t -> metadata:Yojson.Safe.t -> ('a, string) result) ->
  Yojson.Safe.t -> ('a outcome, string) result
(** [Executor_http] already checked the HTTP response, JSON-RPC ID and object
    keys. Require the terminal tool envelope and matching text and structured
    data before checking the particular write. *)
