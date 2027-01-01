(** Status of the running station on its private operator port. *)

type t = {
  active : unit -> Radio_station.Config.t option;
  (** Last accepted station including its effective timetable. *)
  spots : reload:bool -> (int option, string) result;
  (** Read the live count, or validate the new list on [reload] without
      publishing it. Absent when that list has been retired. *)
  spotify_toml : string option;
  library : Radio_sounds.Library.inputs;
  services : Radio_search.Services.t;
}

val check_edit :
  Radio_store.Database.t -> Radio_station.Config.t ->
  (Radio_station.Config.t, Radio_station.Desk.problem) result
(** A scheduling conflict is actionable by the operator. Failure to read
    the records stays private. Check both in one database snapshot. *)

val status :
  t -> Radio_store.Database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  now:(unit -> float) -> fits:(Yojson.Safe.t -> bool) -> (Yojson.Safe.t, Radio_store.Command.trouble) result
(** One snapshot and instant for all presenters, the catalogue count,
    the schedule and the operating mode. Show the last live lineup with
    a warning if settings conflict with a pop-up or an override. A failed
    record read remains an error. No login or path is returned. *)

val reload :
  t -> Radio_store.Database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  now:(unit -> float) -> fits:(Yojson.Safe.t -> bool) -> mark_effect:(unit -> unit) ->
  (Yojson.Safe.t, Radio_store.Command.trouble) result
(** Prepare the catalogue without a writer. Check the merged timetable
    and response before writing either list. The caller invalidates
    settings and search state after success. *)
