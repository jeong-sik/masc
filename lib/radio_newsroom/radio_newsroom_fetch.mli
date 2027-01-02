val run : (unit -> ('a, string) result) -> ('a, string) result
(** Isolates a failed feed or summary from the other publishers. *)

val editions :
  fetch:(Radio_reports.Feeds.t -> ('a, string) result) ->
  Radio_reports.Feeds.t list -> (string * ('a, string) result) list
(** Request the selected feeds together. Keep each failure local to its feed. *)

type 'a replies = (string * ('a, string) result) list
type 'a collection = Complete of 'a replies | Deadline of 'a replies

val collect :
  sw:Eio.Switch.t -> mono:_ Eio.Time.Mono.t ->
  fetch:(Radio_reports.Feeds.t -> ('a, string) result) ->
  Radio_reports.Feeds.t list -> 'a collection
(** One edition with a monotonic deadline, in request order. Report
    outstanding feeds as failures. On [Deadline] the caller owns any
    remaining requests on [sw], including a blocked DNS resolver. *)
