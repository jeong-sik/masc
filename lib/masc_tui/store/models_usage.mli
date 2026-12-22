(** How much of its allowance an account has used, and when that is filled
    again. *)

open Masc_tui_core
open Masc_tui_protocol.Wire_models

type t =
  | Part of {
      name : Say.t;  (** [5시간], [주간]. *)
      used : float;  (** Can pass 1. *)
      full_again : float option;  (** Only while it is still to come. *)
    }
  | Balance of { name : Say.t; left : string }

val of_account : now:float -> account -> t list
(** Without a line the provider says nothing of. *)

val percent : float -> int

val is_nearly_full : float -> bool
(** Little is left before the account rests. *)

val sentence : clock:Models_words.clock -> t -> Say.t
