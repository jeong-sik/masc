(** A new look at the presenter's outstanding call during station audio.
    Read everything in the transaction that will reserve the line. *)

type floor = {
  quiet : bool;
  stopped : bool;
  stage : bool;
  question : bool;
  closing : bool;
  queued : bool;
}

val check :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  floor:floor -> outputs:string list -> last:(unit -> (string option, string) result) ->
  sound:(Radio_store_piece.kept -> (bool * bool, string) result) ->
  (Radio_store_recipients.decision, string) result
(** [quiet] requires an observation by a committed clock in this programme.
    [last] identifies the last audible start when there is no current row.
    [sound] gives current clearance and whether the piece is station fill.
    A colleague's bulletin can postpone the original call. A new queue
    or a later delivered song cue can retire it. *)
