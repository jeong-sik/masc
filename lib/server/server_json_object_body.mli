(** The JSON object a route reads from its request body. *)

val fields : string -> ((string * Yojson.Safe.t) list, string) result
(** The members of the body in order. [Error] carries the sentence the route
    answers with: [invalid json: <parser detail>] when the text does not parse,
    and [JSON object body required] when it parses to anything but an object. *)

val unique_json_fields : Yojson.Safe.t -> bool
(** Every object in the submitted value has distinct member names. *)

val workspace_fields :
  config:Workspace.config -> string ->
  ((string * Yojson.Safe.t) list * Yojson.Safe.t option, string) result
(** Check a supplied [expected_workspace] before use. Return the other
    fields without duplicates, including nested answers, and the matched
    scope if the caller supplied one. *)
