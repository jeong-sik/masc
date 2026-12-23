(** What the table asks the operator: what their character does this round,
    and how to go on when a narration could not be used.

    The host takes an ask's id again only with the same body, so a change of
    the words is answered [request_id_reused] by an ask that is open. *)

val retry : string
val stop : string
(** The two answers to a refused narration. *)

val decision_questions : string -> string list
(** The one question of a decision. *)

val decision : Trpg_state.t -> Yojson.Safe.t option
(** [None] while no decision is asked. *)

val declaration_questions : string -> string list
(** What the character does, in words, and then the choice. *)

val declaration : Trpg_state.t -> Yojson.Safe.t option
(** [None] while the operator's seat is asked nothing. *)
