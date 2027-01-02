(** Private connection to the station. A listener supplies only the body of
    a request, reaction or report. The host supplies the output names,
    the last station document accepted for playout on listener writes, and
    requests the station clock with [null] or supplies a fixed instant.
    A newly written request and its signals commit before the station
    learns of the wake. A receipt check never enqueues a second signal. *)

val protocol : Yojson.Safe.t

val serve :
  input:Eio.Buf_read.t -> write:(string -> unit) ->
  state:string -> station:string -> int
(** Handle one station until EOF. Leave its committed hourly totals in place. *)
