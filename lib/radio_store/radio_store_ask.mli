(** The record of one question that a presenter puts to a guest. *)

module Laws = Radio_panel_laws

type kept = {
  ask : Laws.ask;
  review : string option;  (** The review that its answer needs before it is heard. *)
  shared : bool;  (** The guest lets others review the answer. *)
  reason : string option;  (** Why it has no answer. *)
  created_at : float;
  updated_at : float;
  question : Radio_store_piece.kept option;  (** The piece that asks it, as it is now. *)
  reply : Radio_store_piece.kept option;
}

val exchange : kept -> Laws.exchange
val state_to_string : Laws.state -> string

(** {1 Rows} *)

val rows :
  Radio_store_database.t -> ?from:string -> ?extra:string list -> string -> Addon_database.value list ->
  (kept -> Addon_database.row -> ('a, string) result) -> ('a list, string) result
(** [rows db condition values read]. In the condition [a] is the question's
    record, and [q] and [r] are the pieces of the question and of its answer.
    What [extra] asks starts at column {!after_the_columns}. *)

val after_the_columns : int

val found :
  Radio_store_database.t -> ?from:string -> string -> Addon_database.value list -> (kept list, string) result

val find : Radio_store_database.t -> string -> (kept option, string) result
val by_question : Radio_store_database.t -> string -> (kept option, string) result
val by_reply : Radio_store_database.t -> string -> (kept option, string) result

type order = By_question | By_reply | Latest_question

val in_slot :
  Radio_store_database.t -> channel:string -> first:int -> past:int -> programme:string option ->
  range:(int * int) option -> after:float option -> restart:bool -> previous:(float option * string option) ->
  order:order -> (kept list, string) result
(** Candidates for the live recap and the closed shift. A start range
    is exclusive at the lower bound, inclusive at the upper bound.
    [previous] is the earliest decision that can still lead to a
    presenter's return. Each caller checks the joined voices and actual
    airtime before including a candidate. *)

val conversation : Radio_store_database.t -> channel:string -> thread:string -> (kept list, string) result
(** The last turn first. *)

val add : Radio_store_database.writing -> kept -> (unit, string) result
val save : Radio_store_database.writing -> kept -> (unit, string) result
(** Writes its decision. *)
