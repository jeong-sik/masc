(** The one-line strip that offers the next approval without leaving the screen. *)

open Masc_tui_core

val fast_approval_entry_access : Attention.entry -> Rbac.route_access
(** Authority for the entry in the approval strip and its contextual actions. *)

val fast_approval_strip_item : Model.t -> Attention.entry option
