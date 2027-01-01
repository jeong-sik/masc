(** The JSON object a route reads from its request body. *)

val fields : string -> ((string * Yojson.Safe.t) list, string) result
(** The members of the body in order. [Error] carries the sentence the route
    answers with: [invalid json: <parser detail>] when the text does not parse,
    and [JSON object body required] when it parses to anything but an object. *)

val nonblank_field :
  (string * Yojson.Safe.t) list -> string -> (string, string) result
(** Require a nonblank string without editing the value. The caller supplies
    fields already checked for duplicate keys by [workspace_fields]. *)

val decision_keeper : (string * Yojson.Safe.t) list -> (string, string) result
(** A Keeper name with leading or trailing whitespace cannot safely select a
    Keeper. Reject it before access checks or looking up the request. *)

val unique_json_fields : Yojson.Safe.t -> bool
(** Every object in the submitted value has distinct member names. *)

val workspace_fields :
  config:Workspace.config -> string ->
  ((string * Yojson.Safe.t) list * Yojson.Safe.t option, string) result
(** Check a supplied [expected_workspace] before use. Return the other
    fields without duplicates, including nested answers, and the matched
    scope if the caller supplied one. *)
