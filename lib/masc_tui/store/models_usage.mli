(** How much of its allowance an account has used, and when that is filled
    again. *)

open Masc_tui_core
open Masc_tui_protocol.Wire_models

type t =
  | Part of {
      name : Say.t;  (** [5시간], and with its label [주간 · gemini-weekly]. *)
      used : float;  (** Can pass 1. *)
      full_again : float option;  (** Only while it is still to come. *)
    }
  | Balance of { name : Say.t; left : string }

val of_account : now:float -> account -> t list
(** Without a line the provider says nothing of. *)

val tightest : now:float -> account -> (Say.t * float) option
(** The limit it comes to first, and how much of that is used. One that has been filled
    again since the provider spoke of it is left out: nobody knows how much of it is
    used by now. *)

val percent : float -> int

val is_nearly_full : float -> bool
(** Little is left before the account rests. *)

val sentence : clock:Models_words.clock -> t -> Say.t

val heard : clock:Models_words.clock -> account -> Say.t list
(** When the lines were heard, where that was on an earlier day, and which of them
    unless it is all. Some accounts tell of their allowance only while they
    answer. *)
