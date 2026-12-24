(** Where the table's screen is, as a row on its own lane. It is not a fact of
    the log, so it is not one of the table's rows. *)

type t =
  | Waiting of int  (** The port has not been taken yet. *)
  | Taken of int  (** Another program holds the port. *)
  | Serving of int

val most_port : int
val row : t -> since:float -> Yojson.Safe.t

val widest : Yojson.Safe.t
(** The longest row that the screen may have. A write is measured with it, so
    the replies still fit when this row changes on its own. *)
