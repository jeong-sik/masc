(** Typed fields of the objects a persisted queue is made of.

    [context] names the object in the error: a field [f] of the wrong kind
    says ["context.f must be ..."], an absent one ["context missing required
    field f"]. *)

type fields = (string * Yojson.Safe.t) list

val assoc_fields : context:string -> Yojson.Safe.t -> (fields, string) result
val required_field : context:string -> string -> fields -> (Yojson.Safe.t, string) result

val optional_field : string -> fields -> Yojson.Safe.t option
(** [None] when the field is absent or null, as for every optional reader
    here. *)

val string_field : context:string -> string -> fields -> (string, string) result
val optional_string_field : context:string -> string -> fields -> (string option, string) result
val bool_field : context:string -> string -> fields -> (bool, string) result
val float_field : context:string -> string -> fields -> (float, string) result
val optional_float_field : context:string -> string -> fields -> (float option, string) result
val int_field : context:string -> string -> fields -> (int, string) result
val int64_field : context:string -> string -> fields -> (int64, string) result

val list_of_json :
  context:string -> (Yojson.Safe.t -> ('a, string) result) -> Yojson.Safe.t -> ('a list, string) result
(** Every element parsed in order; the first error is the answer. *)

val list_field :
  context:string -> string -> (Yojson.Safe.t -> ('a, string) result) -> fields -> ('a list, string) result
