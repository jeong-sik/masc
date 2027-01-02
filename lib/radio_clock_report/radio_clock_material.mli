(** The station and its retrospective report share clock-material.toml. *)

val station :
  kind:string -> name:string -> booked:bool -> chapter:bool -> (Radio_clock_laws.playing, string) result
(** The purpose of a signal and the presence of an hourly slot on an ad
    distinguish them from recordings between chapters. *)

val unlabelled : kind:string -> Radio_clock_laws.playing -> (Radio_clock_laws.playing, string) result
(** Refuse an impossible sound for this kind of segment. *)

val classify :
  kind:string ->
  Radio_clock_laws.action ->
  Radio_clock_laws.playing ->
  string option ->
  (Radio_clock_laws.material, string) result
(** The report sees neither the slot nor the purpose. [None] denotes
    a start without a station play, including a standby ID. *)
