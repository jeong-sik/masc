(** News of the station for the pages that are open, as it happens. *)

type t
type listener

val create : unit -> t

val join : t -> channel:string -> client:string -> (listener, Radio_web_laws.seat) result
(** Refused: [Full] when 256 listen or the station closes, [Enough] when this
    client has eight. *)

val leave : t -> listener -> unit

val say :
  t -> channel:string option -> category:string -> reason:string -> (string * Yojson.Safe.t) list -> at:float -> unit
(** To everybody on that channel, or to all. Nobody is waited for: a listener
    who has 32 left to hear misses the oldest. *)

type heard =
  | News of Yojson.Safe.t
  | Quiet  (** Nothing for as long as was asked. *)
  | Over  (** The station closes. *)

val hear : _ Eio.Time.clock -> listener -> quiet:float -> heard

val close : t -> unit
