(** One sender for a station. Selection and revalidation use the same
    database as playout. Only the network call runs outside the writer. *)

type t

type 'a controls = {
  connected : unit -> bool;
  generation : unit -> int;
  early : unit -> bool;
  check : 'a;
  urgent : Radio_store.Database.t -> Radio_store.Signal.kept -> at:float -> (bool, string) result;
}
(** [connected] means the host has received its tools. [generation]
    advances when it reconnects. [early] permits private panel questions.
    [check] makes the final assignment check and holds or retires an
    obsolete request. Before returning [Keep_waiting], postpone it or
    end it so other calls can use its line. [urgent] is its read-only
    counterpart for a live call that might need a line used by a
    preparation. *)

type station = Radio_calls_line.check controls

val create : unit -> t

val wake : t -> unit
(** Call after a committed change or a host connection. *)

val controller_ready : t -> generation:int -> unit
(** Notify once the authenticated host can accept calls. The generation
    is the same increasing serial read by [controls.generation]. Repeated
    and older notifications are harmless. No I/O on the handshake path.
    The sender checks the current mode and controller after obtaining
    its writer, and remembers the return only after commit. *)

val unconfirmed :
  t -> Radio_store.Database.t -> current:(Radio_store.Signal.kept -> (bool, string) result) ->
  (int, string) result
(** Mismatched receipts for still-pending calls of this sender.
    [current] verifies the original assignment in the same database
    snapshot. A paused call stays on watch and does not count. *)

val run :
  Eio_unix.Stdenv.base -> t -> Radio_store.Database.t -> Radio_calls_line.t -> station ->
  warn:(string -> unit) -> (unit, string) result
(** Run until cancellation. A destination is occupied until its prior
    attempt finishes, including cancellation. A second loop for this
    sender is refused. Errors go to the station operator via [warn]. *)

val run_reviewed :
  Eio_unix.Stdenv.base -> t -> Radio_store.Database.t -> Radio_calls_line.t -> Radio_calls_line.inspect controls ->
  warn:(string -> unit) -> (unit, string) result
(** Like [run], with a separate publication for each committed
    decision. The urgent check remains read-only. A failed publication
    goes to [warn] and does not suppress an already reserved call.
    [warn] must be nonblocking and must not raise. *)
