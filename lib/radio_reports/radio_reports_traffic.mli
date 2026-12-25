(** How fast the traffic of Seoul moves, from the city's traffic centre. *)

type condition =
  | Smooth
  | Slow
  | Jammed

type speed = {
  tenths : int;  (** Of a kilometre an hour. *)
  condition : condition;
}

type t = {
  checked : float;  (** When we asked: the answer does not say when it was measured. *)
  city : speed;
  centre : speed;
}

val source : string
(** Its address. *)

val parse : string -> date:string -> age:string -> now:float -> (t, string) result
(** [date] and [age] are the headers with these names, [age] ["0"] when there
    is none. Refuses an answer that is not from this minute. *)

val words : t -> string
