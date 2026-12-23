open Masc_tui_core
open Masc_tui_protocol

type tone = Normal | Muted | Heading | Failure

val time : tz_offset_sec:int -> float -> string
val last_run_label : lang:Say.lang -> Wire_schedules.schedule_row -> string * Theme.status_token

val lines :
  lang:Say.lang -> tz_offset_sec:int -> width:int -> show_history:bool ->
  Wire_schedules.schedule_row -> Work_store.t -> (tone * string) list
(** The detail viewport and its scroll bound use these same wrapped rows. *)
