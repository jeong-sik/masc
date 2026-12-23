(** The Models screen: who pays and answers, and which model comes first
    (RFC models-are-accounts-and-orders D10). *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_store

type look = {
  theme : Theme.t;
  lang : Say.lang;
  clock : Models_words.clock;
  is_focused : bool;  (** The keys go to this screen now. *)
}

val draw : Cell_grid.t -> rect:Rect.t -> look -> Models_store.t -> unit
