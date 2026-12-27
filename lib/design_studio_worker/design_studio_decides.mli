(** What a person decides in a round. The Keeper that asks names it, and the
    person reads it above the question. *)

type t =
  | Look  (** Colours, letters and shapes. *)
  | Build  (** What is seen first, and how the rest lies around it. *)
  | Parts  (** What is in it. *)
  | Words  (** What it says. *)
  | Ready  (** Whether it goes out as it is. *)

val all : t list
val text : t -> string

val word : t Argument_shape.t
(** One of their words. *)

val of_text : string -> (t, string) result
