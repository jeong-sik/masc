(** What somebody has of a release: the names, promises and parts that they
    build with, its page, what it is printed for, and who chose it.
    {!Design_records_laws} holds the pieces of two releases against each other. *)

module Laws = Design_records_laws
module Words = Design_studio_words

type t = (string, string) Laws.piece list
(** Each is called what a Keeper is told of it. *)

val of_a_draft :
  Words.t -> frames:string list -> round:int option -> print:Design_studio_protocol.print option -> t
(** [round]: the one in which a person chose the draft. *)

(** What is otherwise in the later one of two releases. *)
type difference = {
  gone : string list;
  promised : string list;  (** Promises that the earlier one did not make in these words. *)
  added : string list;
  changed : string list;
}

val since : t -> t -> difference
(** The earlier one comes first. *)
