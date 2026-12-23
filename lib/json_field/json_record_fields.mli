(** Required fields of a stored JSON record whose object is already open.
    [context] names the record, and an error names the field it could not take:
    ["<context>: missing required field \"<key>\""] or
    ["<context>.<key>: expected JSON string"]. *)

type fields = (string * Yojson.Safe.t) list

val members : context:string -> Yojson.Safe.t -> (fields, string) result
(** The fields of a JSON object, in order, repeats included. *)

val member : context:string -> fields -> string -> (Yojson.Safe.t, string) result
(** A present [null] is [Ok `Null]. *)

val string : context:string -> fields -> string -> (string, string) result

val non_blank_string :
  context:string -> fields -> string -> (string, string) result

val nullable_non_blank_string :
  context:string -> fields -> string -> (string option, string) result

val int : context:string -> fields -> string -> (int, string) result

val unix_time : context:string -> fields -> string -> (float, string) result
(** A finite float or an integer. *)

val list : context:string -> fields -> string -> (Yojson.Safe.t list, string) result
