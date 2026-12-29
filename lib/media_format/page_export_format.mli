(** What a published artifact can be exported to: one HTML or Markdown file that
    holds its pictures, or a document that a shared draft exports to as well. *)

type t =
  | Html
  | Markdown
  | Document of Export_format.t

val all : t list

val to_string : t -> string
(** ["html"], ["markdown"], or the token of the {!Export_format.t}. *)

val of_string : string -> t option
(** Strict inverse of {!to_string}. *)

val extension : t -> string
(** File extension with leading dot. *)

val output_filename : t -> string
(** The name the document renderer worker gives its result. *)

val content_type : t -> string
