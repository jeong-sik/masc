(** The package records which participants owned its ports. The installer
    cannot recover the previous timetable from the operator's current file. *)

val record : installation:string -> roster:Radio_station_wiring.roster -> steer:bool -> string
(** TOML stored beside the policy inside the immutable package. Only the
    return option, station labels and ordered roles are recorded. *)

val read :
  installation:string -> string -> (Radio_station_wiring.roster * bool, string) result
(** A damaged or incomplete record cannot authorize adding or removing lines. *)

val complete_replacement :
  before:Radio_station_wiring.roster -> after:Radio_station_wiring.roster -> bool
(** A complete replacement of the on-air participants requires a manual
    publication under the station's existing upgrade contract. *)
