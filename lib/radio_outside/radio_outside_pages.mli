(** What others publish, as it is now. [Error] says who did not answer, or what
    was wrong with the answer. *)

val weather :
  Radio_outside_web.send -> now:(unit -> float) -> (Radio_reports.Weather.t, Radio_reports.Weather.refusal) result

val traffic :
  Radio_outside_web.send -> now:(unit -> float) -> (Radio_reports.Traffic.t, Radio_reports.Traffic.refusal) result

val articles : Radio_outside_web.send -> Radio_reports.Feeds.t -> (Radio_reports.Articles.t list, string) result

val preview :
  Radio_outside_web.send -> Radio_reports.Feeds.publisher -> address:string -> headline:string ->
  (Radio_reports.Articles.preview, string) result
(** Read only an article of this publisher. Keep the publication time
    separate from the feed's timestamp and the time of the request. *)

val summary :
  Radio_outside_web.send -> Radio_reports.Feeds.publisher -> address:string -> headline:string ->
  (string, string) result
(** From the page of an article. No page is asked for when this is not the
    address of an article of the publisher. *)
