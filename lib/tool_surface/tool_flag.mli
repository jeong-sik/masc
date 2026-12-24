(** A built-in tool whose entire input is one optional boolean. *)
type t

val of_schema : Masc_domain.tool_schema -> t
(** Bind the field and its default once, at registration. An incompatible
    declaration raises [Invalid_argument] before a handler can be published. *)

val read : t -> Yojson.Safe.t -> (bool, string) result
(** Use the declared default only for omission. Require an object, reject
    unknown names, repeated keys and non-boolean values. *)
