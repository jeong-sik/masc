(** Observations made after the station has settled its queue and made
    the cut. These reads never start or interrupt any sound. *)

module Laws = Radio_breaks_laws

type review = { pending : bool; holds : bool }

val review :
  Radio_store_database.t -> channel:string -> host:string ->
  current:(Radio_store_script.kept -> (bool, string) result) ->
  playing:Radio_store_piece.kept option -> fill:bool -> awaiting:bool -> (review, string) result
(** [pending] concerns the presenter's own current copy. [holds] also
    checks the delivery of the front script. [awaiting] is the durable
    microphone wait that a station notice can cover after a song. *)

val finished_line :
  Radio_store_database.t -> Radio_store_shifts.kept -> programme:string ->
  since:float -> now:float -> (bool, string) result
(** A complete line of this assignment reached into the closing window.
    An unanswered question or another presenter's bulletin cannot count. *)

val song :
  eligible:bool -> ready:bool -> now:float -> ends:float -> lead:int -> delay:int ->
  sent:float option -> (Laws.song_cue, string) result
(** [lead] and [delay] are seconds from the station settings. [sent]
    is the first pre-break call for this specific song, in seconds since
    the epoch. All comparisons include the fractional clock sample. *)

val relief :
  away:bool -> queued:bool -> fits:bool -> outstanding:bool ->
  delay:int -> now:float -> since:float option -> (bool, string) result
(** A disabled timer, an occupied queue or an open invitation cannot
    begin another offer. *)
