(** One sender for a station. Selection and revalidation use the same
    database as playout. Only the network call runs outside the writer. *)

type t

type station = {
  connected : unit -> bool;
  generation : unit -> int;
  early : unit -> bool;
  check : Radio_calls_line.check;
  urgent : Radio_store.Database.t -> Radio_store.Signal.kept -> at:float -> (bool, string) result;
}
(** [connected] means the host has received its tools. [generation]
    advances when it reconnects. [early] permits private panel questions.
    [check] makes the final assignment check and holds or retires an
    obsolete request. Before returning [Keep_waiting], postpone it or
    end it so other calls can use its line. [urgent] is its read-only
    counterpart for a live call that might need a line used by a
    preparation. *)

val create : unit -> t

val wake : t -> unit
(** Call after a committed change or a host connection. *)

val run :
  Eio_unix.Stdenv.base -> t -> Radio_store.Database.t -> Radio_calls_line.t -> station ->
  warn:(string -> unit) -> (unit, string) result
(** Run until cancellation. A destination is occupied until its prior
    attempt finishes, including cancellation. A second loop for this
    sender is refused. Errors go to the station operator via [warn]. *)
