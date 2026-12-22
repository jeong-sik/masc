(** What the Models screen says of its own: the save on its way, why one
    stopped, what the last one did, a file that changed, a read that failed. *)

open Masc_tui_core

type placed =
  | Everything
  | Not_beside_a_line  (** The list shows the rest itself, see {!beside}. *)

val of_store :
  clock:Models_words.clock -> placed -> Models_store.t -> Models_sentence.t list

val beside : Models_store.t -> (Models_rows.t * Say.t) list
(** What the server refused, each at the line it is about. *)
