(** Terminal results of the workspace's MCP writes. An unverified response
    is a decoding error. Only the server's own refusal is [Refused]. *)
type 'a outcome = Recorded of 'a | Refused of string

val without_failure : Yojson.Safe.t -> (unit, string) result

val decode :
  tool:string ->
  verify:(data:Yojson.Safe.t -> metadata:Yojson.Safe.t -> ('a, string) result) ->
  Yojson.Safe.t -> ('a outcome, string) result
(** [Executor_http] already checked the HTTP response, JSON-RPC ID and object
    keys. Require the terminal tool envelope and matching text and structured
    data before checking the particular write. *)
