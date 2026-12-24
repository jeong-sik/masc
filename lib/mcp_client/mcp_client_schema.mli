(** The input contract of one admitted remote tool. *)
type t

val unambiguous : Yojson.Safe.t -> bool
(** Every object has distinct keys, and every numeric value is finite. *)

val prepare : modern:bool -> Yojson.Safe.t -> (t, string) result
(** Keep the wire schema unchanged. Require an object schema and reject
    repeated keys and nonfinite literals. Legacy object schemas can omit
    [type] or give it as an object-only array. Only modern tools declare
    parameter headers. [Error] says what is wrong with the schema. *)

val matches : t -> Yojson.Safe.t -> bool
(** Compare object members by key, arrays by position, and mixed
    integer and floating point numbers only at exact integral values. *)

val headers : t -> Yojson.Safe.t -> ((string * string) list, string) result
(** Project arguments through the paths checked at catalog admission.
    Shared prefixes are visited once. A repeated path member is ambiguous. *)
