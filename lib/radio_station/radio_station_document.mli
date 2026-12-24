(** The settings as the JSON the station's identity is taken from.

    The store keeps that identity beside what it wrote under a schedule, and a
    draft from another identity is dropped. So a setting that came later is
    left out while it has its default, and the identity of a station that
    does not use it stays the same. *)

val to_json : Radio_station_config.t -> Yojson.Safe.t

val revision : Radio_station_config.t -> (string, string) result
(** The SHA-256 of the settings, the same as [StationConfig.revision] of
    [addons/radio/models.py] gives for the same file. *)
