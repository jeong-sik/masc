(** The three reads of one Keeper journal over HTTP:
    [/api/v1/keepers/<name>/<journal>/receivers], [records] and [hints], each
    with the raw name in it. *)

type t = Receivers of string | Records of string | Hints of string

val of_path : journal:string -> string -> t option
(** [journal] is the path segment that names it, such as ["native-tasks"]. *)

val keeper_name : t -> string
(** As the path spells it. It has not passed {!Keeper_id.Keeper_name}. *)

val strict_query :
  Httpun.Request.t -> string list -> ((string * string) list, unit) result
(** The query fields, each once and with one value. A field outside the list
    is an [Error]: no spelling grants invocation authority or selects a
    workspace. *)

val after_cursor :
  cursor:(store_id:string -> after_sequence:int -> ('cursor, _) result) ->
  (string * string) list ->
  ('cursor option, unit) result
(** The cursor of [store_id] and [after_sequence], which come together or not
    at all. The number is spelled in plain decimal. *)
