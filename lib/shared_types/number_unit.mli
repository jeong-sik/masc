(** What a configured number measures. A client formats and draws the number
    from this alone, never from the key name. Every registry row that holds a
    number names one, so a row without it does not compile. *)
type t =
  | Count  (** How many of something: items, retries, streams, CPUs. *)
  | Tokens
  | Pixels
  | Bytes
  | Kibibytes
  | Seconds  (** How long one wait, deadline, age or lifetime lasts. *)
  | Seconds_between  (** How long between two runs of something that repeats. *)
  | Days
  | Per_second  (** How many in one second. *)
  | Multiple  (** Times another value, which the field's description names. *)
  | Percent
  | Plain  (** A number that measures nothing: a port, a sampling temperature. *)
[@@deriving enumerate]

val to_wire : t -> string
(** The ["unit"] member of a settings field: the constructor in snake case. *)
