(** The foundation of a draft: one decision a line, as the engine read it. What
    a line means is the engine's to know. Which order the names are computed in,
    and what a change or another design's lines make of them, is
    {!Design_lines_laws}. *)

module Laws = Design_lines_laws

(** What a draft can take from another one. *)
type facet = Colour | Type | Scale | Space | Shape | Motion

val facets : facet list
(** In the order in which they are taken. *)

val facet_text : facet -> string

val facet : facet Argument_shape.t
(** One of their words. *)

val by_facet : 'a Argument_shape.t -> (facet * 'a) list Argument_shape.t
(** An object that may have such a value for each facet. *)

(** Where a line stands. *)
type sort =
  | Top  (** Above the headings. *)
  | Under of facet
  | Promise of facet option  (** The facet that it watches. [None] when it cannot be read. *)

val sorts : sort list
val sort_text : sort -> string

type said = {
  written : string;  (** The whole line, without its indent. *)
  wrong : string option;  (** Why the engine cannot read it. *)
}

type line = (string, sort, said) Laws.line
type t = { name : string; about : string option; lines : line list }

val shape : t Argument_shape.t
val to_json : t -> Yojson.Safe.t

val text : t -> string
(** As somebody writes it: the headings in their order, then the promises. *)

(** {1 The order of its names} *)

(** What is wrong with a name. A promise that cannot be measured is no flaw. *)
type flaw =
  | Cannot_be_read of line list  (** All of them, and the promises that cannot be read either. *)
  | Decided_twice of string
  | One_in_css of { first : string; later : string }
      (** [title.size] and [title-size]: the page has both as [--title-size]. *)
  | Lacks of { who : string; what : string }
  | Runs_in_a_circle of string list

val in_css : string -> string
(** What the page calls a name of the foundation. *)

val order : t option -> (string list, flaw) result
(** The names that have a value, each after those that it needs. A draft whose
    foundation has a flaw is kept and cannot be drawn. *)

(** A line to send for one that is at fault. *)
type mending =
  | Write of string  (** ["paper = "], of which only its author knows the rest. *)
  | Drop of string

val mending : t -> flaw -> mending list
(** What puts this foundation in order, once the lines are written to their end.
    A flaw that lies behind this one can show then. *)

(** {1 Another foundation out of this one} *)

type change = (string, sort, said) Laws.change

val change : change Argument_shape.t
(** [{"set": line}] or [{"drop": name}]. *)

val amend : change list -> t -> (t, string) result
(** [Error] is a name to drop that is not there. *)

val cross : (facet * t) list -> t -> t * string list
(** With the lines of these facets out of those foundations, and the lines that
    they need. The names are those of the same facets that kept their value all
    the same: the other foundation has no line for them. *)

val differ : t option list -> facet list
(** The facets under which these do not all say the same. *)

val changed : t option -> t option -> string list
(** The names that have another line in the second one, or a line in one of the
    two only. *)
