(** Answering the station. *)

val chosen : (Radio_heard_programmes.t, string) result -> string -> bool
(** Whether a programme is in the settings. While they cannot be read each one
    counts as chosen, so that a typing error costs no words. *)

val serve :
  clock:_ Eio.Time.clock ->
  tools:Radio_heard_listen.tools ->
  settings:(unit -> (Radio_heard_programmes.t, string) result) ->
  records:Radio_heard_records.t ->
  input:_ Eio.Flow.source ->
  output:_ Eio.Flow.sink ->
  unit
(** Reads the questions of {!Radio_heard_wire} until the input ends, and then
    stops listening. Other questions are answered while it listens. [settings]
    are read again for each question and each programme, so that a change counts
    at once. While they cannot be read it does not begin to listen, and removes
    only the words whose time is over. It looks for those every minute.
    @raise Failure when they cannot be removed. *)
