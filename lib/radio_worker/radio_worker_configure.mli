(** Status of the running station on its private operator port. *)

type t = {
  active : unit -> Radio_station.Config.t option;
  (** Last accepted station including its effective timetable. *)
  spots : unit -> int option;
  (** The live list's length, absent when that list has been retired. *)
  spotify_toml : string option;
}

val status :
  t -> Radio_store.Database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  now:(unit -> float) -> fits:(Yojson.Safe.t -> bool) -> (Yojson.Safe.t, Radio_store.Command.trouble) result
(** One snapshot and instant for all presenters, the catalogue count,
    the schedule and the operating mode. Show the last live lineup with
    a warning if settings conflict with a pop-up or an override. A failed
    record read remains an error. No login or path is returned. *)
