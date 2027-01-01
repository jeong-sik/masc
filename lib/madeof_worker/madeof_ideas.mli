(** How the ideas for a page are gathered and narrowed down. Three are asked
    for, apart from each other. When all three came they are ranked twice, the
    second time in the opposite order, so that the place an idea is read in does
    not decide. Everything here is a function of what was answered. *)

(** {1 Facts} *)

type sheet = private { text : string; ids : string list }
(** A Markdown text with tables whose first column numbers the facts. *)

val sheet : string -> (sheet, string) result
(** The refusal continues a sentence that begins with what holds the facts. *)

(** {1 Answers} *)

type slot = One | Two | Three
type round = Forwards | Backwards
type part = Idea of slot | Ranking of round

val slots : slot list

val part_name : part -> string
val part_of_name : string -> part option

val output : part -> string
(** The exact output of the package that answers it. *)

type idea = private {
  name : string;
  opening : string;
  sent : (string * Yojson.Safe.t) list;  (** Every field of the answer, these two among them. *)
}

type note = { strong : string; weak : string }

type answer

val read : sheet -> gathering:string -> part -> Yojson.Safe.t -> (answer, string) result
(** An idea says everything asked of it and rests on facts that the sheet has. A
    ranking places all three, told in the names that they were read by. *)

val missed : part -> why:string -> final:bool -> answer
(** [final]: asking again would come to the same. *)

val draw : seed:string -> int -> 'a list -> 'a list
(** So many of these, or all when there are fewer, each at most once. The same
    seed draws the same. *)

val reading_order : gathering:string -> round -> (string * slot) list
(** The ideas as a ranking reads them, each with the name it has there. That name
    says nothing of who wrote the idea. *)

(** {1 What is next} *)

type t

val begun : t

val hear : t -> answer -> t
(** The first usable answer to a question stays. *)

val reopen : t -> t
(** Every question without an answer can be asked again, as if it never had been. *)

type ask = { part : part; attempt : int; again : string option }
(** [again]: why the last answer could not be used. *)

type next =
  | Ask of ask list  (** All that wait for an answer now. *)
  | Keep of slot list
      (** The better one first: the two that stand highest in the rankings, or all
          that came when nobody ranked them. *)

val next : t -> next

val idea : t -> slot -> idea option
val came : t -> slot list

val is_ranked : t -> bool
(** Without a ranking, the order of the ideas that are kept says nothing. *)

val notes : t -> slot -> note list
val misses : t -> (part * string) list
(** Why each answer that could not be used could not. *)
