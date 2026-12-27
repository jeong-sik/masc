(** What was made elsewhere, as the engine reads it. It says what it found and
    what it did not, and fetches nothing. *)

module Loss = Design_studio_loss
module Wire = Design_studio_wire

val largest : int
(** So many bytes can be read as text. A picture is looked at, and may have more. *)

type source =
  | Page
  | Css  (** Its custom properties. *)
  | Tokens  (** Design tokens, as JSON. *)
  | Tailwind  (** The theme in a style sheet. *)
  | Design_md

val source_text : source -> string
val sources : (string * source) list
val source : source Argument_shape.t

type t = {
  foundation : string;  (** Its text. *)
  sheet : string option;
      (** The page again, with names of the foundation in the place of its values. A
          {!Page} has one. *)
  told : string list;
      (** What was found and what was not, in lines that find room in one answer. *)
  lost : Loss.t list;  (** All that did not come along as it was. *)
}

val question : source -> bytes:string -> name:string -> lang:string -> t Wire.question
(** Reads a foundation with this name off these bytes. *)

val colours : bytes:string -> string list Wire.question
(** Those of a picture that could be the paper, the ink or the accent of a
    foundation, a line each. What they are for, a picture does not say. *)
