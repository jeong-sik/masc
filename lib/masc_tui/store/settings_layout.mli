(** Where the parts of the Settings overlay stand.

    The screen draws from {!view}. How far the tree slides is read from the same
    value. *)

open Masc_tui_core

type panes =
  | Tree_beside_fields of {
      heading : Rect.t;  (** Over the tree; empty in a low overlay. *)
      tree : Rect.t;  (** One row for each category and section. *)
      rule_x : int;
      fields : Rect.t;
    }
  | Fields_alone of { crumb : Rect.t; fields : Rect.t }

type t = {
  bar : Rect.t;  (** One row, for the target, the counts and the search. *)
  rule : Rect.t;
  panes : panes;
}

val view : Rect.t -> t
(** In an overlay of this size, its frame included. *)

val tree_rows : Model.t -> int
(** How many rows of the tree are shown at once; 0 without a tree. *)
