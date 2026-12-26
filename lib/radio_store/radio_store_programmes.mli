(** Operator changes to channels and their programmes while the station runs.
    The worker authenticates the operator before handing over a request. *)

type change
type request = Status | Reload | Change of change

val request : Yojson.Safe.t -> (request, Radio_store_command.trouble) result
(** The [status], [reload], [open_channel], [set_schedule] and [clear_schedule] actions of
    [radio_configure]. Only clearing may name an orphaned timetable. *)

val invoke :
  Radio_store_database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  now:(unit -> float) -> fits:(Yojson.Safe.t -> bool) -> mark_effect:(unit -> unit) -> change ->
  (Yojson.Safe.t, Radio_store_command.trouble) result
(** Load the base settings under the same lock as the pop-ups and the
    timetables. The resulting station must have a valid lineup, including
    when clearing an override restores the original presenter. [fits]
    measures the actual operator reply before [mark_effect] and any write.
    Refresh the station only after this transaction returns [Ok]. *)
