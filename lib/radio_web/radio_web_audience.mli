(** Private connection to the station. The receiver supplies only the body
    of a report. No receiver identity is returned to any caller. *)

val protocol : Yojson.Safe.t

val serve :
  input:Eio.Buf_read.t -> write:(string -> unit) ->
  state:string -> station:string -> int
(** Handle one station until EOF. Leave its committed hourly totals in place. *)
