(** In what two drafts can be the same or differ. *)

module Foundation = Design_studio_foundation

type t =
  | Facet of Foundation.facet  (** A draft can take it from another one. *)
  | Build  (** Where the things lie, and how large they are. *)
  | Content  (** What the page says. *)

val all : t list
val text : t -> string

val in_words : t list -> string
(** ["colour, type and build"] *)

val word : t Argument_shape.t
(** One of their words. *)

val label : t -> string
(** What a person reads for it. *)
