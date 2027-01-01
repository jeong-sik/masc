(** The ideas for a page between the JSON of the worker and the rules that
    decide. What is asked next, which answers are taken and which ideas are kept
    follows from {!Madeof_ideas_laws}, extracted from proofs/madeof_ideas. *)

module Laws = Madeof_ideas_laws

(** {1 Facts} *)

type sheet = private { text : string; ids : string list }
(** A Markdown text and the unambiguous spellings of its fact numbers.
    Reject partial tables and ambiguous or empty data rows with their line number.
    A number in emphasis or code also accepts its plain spelling. *)

val sheet : string -> (sheet, string) result
(** The refusal continues a sentence that begins with what holds the facts. *)

(** {1 Answers} *)

val part_name : Laws.part -> string
val part_of_name : string -> Laws.part option

val output : Laws.part -> string
(** The exact output of the package that answers it. *)

type idea = private {
  name : string;
  opening : string;
  sent : (string * Yojson.Safe.t) list;  (** Every field of the answer, these two among them. *)
}

type note = { strong : string; weak : string }
type ranking
type answer = (idea, ranking, string) Laws.news

val read : sheet -> gathering:string -> Laws.part -> Yojson.Safe.t -> (answer, string) result
(** An idea says everything asked of it and rests on facts that the sheet has. A
    ranking places all three, told in the names that they were read by. *)

val missed : Laws.part -> string -> Laws.miss -> answer

val roll : seed:string -> int -> int -> int
(** The lot of a turn, for the rules that draw. The same seed rolls the same. *)

val reading_order : gathering:string -> Laws.round -> (string * Laws.slot) list
(** The ideas as a ranking reads them, each with the name it has there. That name
    says nothing of who wrote the idea. *)

(** {1 A page} *)

type t = (idea, ranking, string) Laws.state

val next : t -> string Laws.next
val idea : t -> Laws.slot -> idea option
val notes : t -> Laws.slot -> note list

val misses : t -> (Laws.part * string) list
(** Why each answer that could not be used could not. *)
