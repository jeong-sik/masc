val run : (unit -> ('a, string) result) -> ('a, string) result
(** Isolates a failed feed or summary from the other publishers. *)

val editions :
  fetch:(Radio_reports.Feeds.t -> ('a, string) result) ->
  Radio_reports.Feeds.t list -> (string * ('a, string) result) list
(** Request the selected feeds together. Keep each failure local to its feed. *)
