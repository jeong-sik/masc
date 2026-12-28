(** Priorities for the station's single background song researcher. *)

type t

val create : Radio_store.Notes.t -> t

val request : t -> Radio_store.Cards.song list -> unit
(** The first three distinct choices of a search go to the front of
    a list of at most 24. Repeated choices move up without duplication. *)

val recent :
  t -> Radio_store.Database.t -> channel:string -> now:float -> (Yojson.Safe.t list, string) result

val lookup :
  t -> Radio_store.Database.t -> now:float -> whole:bool -> Radio_station.Track.t ->
  ((Radio_store.Cards.track * Radio_store.Fields.fields) option, string) result
(** Like [recent], read inside the caller's station snapshot. *)

type outcome =
  | Valid_until of float
  | Unanswered of string
  | Malformed of string

val run :
  t -> Radio_store.Database.t -> clock:_ Eio.Time.clock -> now:(unit -> float) ->
  collect:(Radio_store.Notes.t -> now:float -> Radio_store.Cards.song -> outcome) ->
  report:(string -> unit) -> (unit, string) result
(** Run until cancelled. [collect] returns the earliest expiry of
    the answers it used. Retry a failure or a reply that has already
    expired one minute after collection finishes. Errors must be returned
    as outcomes. Keep cancellation visible to the switch owner. *)
