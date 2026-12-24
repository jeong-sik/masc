(** The rows that the table publishes on every observation, all computed from
    the logs.

    A scene's row holds only what the scene said, so it changes once a round:
    a Patchbay cable from it wakes the party when a scene is told, not each
    time that a seat declares. What moves between scenes is in the row of the
    table. *)

val widest_time : float
(** The time whose text is the longest. A write is measured with it where a
    time may still follow. *)

val row : lane:string -> subject:string -> title:string -> at:float -> ?kind:string -> (string * Yojson.Safe.t) list ->
  Yojson.Safe.t

val tallies : ?seconds:float -> Trpg_flow.shown -> Yojson.Safe.t list
(** The campaigns as [trpg_table] lists them. [seconds]: how long the last one
    took, before its time is known. *)

val rows : Trpg_flow.shown -> tallies:Yojson.Safe.t list -> Yojson.Safe.t list
(** [tallies]: as {!tallies} writes them. *)
