(** Interpret a station label using the same package table as clock_state.py.
    None denotes a start without a station play, including a standby ID. *)
val classify :
  kind:string ->
  Radio_clock_laws.action ->
  Radio_clock_laws.playing ->
  string option ->
  (Radio_clock_laws.material, string) result
