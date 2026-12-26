(** The sentences written for the air by the station's own newsroom.
    The clock only looks at recordings. A separate reader can make one
    after the transaction that asked for it has committed. *)

type t
type request
type bulletin

val create : Radio_voices.Reading.t -> t

type offer =
  | Ready of bulletin
  | Unrecorded of request
  | Nothing

val offer :
  t -> Radio_store.Database.t -> Radio_station.Config.t -> channel:string ->
  now:float -> room:float option -> (offer, string) result
(** Within the caller's view of the station. The most urgent ready story
    that fits, or the first one that still needs a recording if none
    fits. Neither reserves a story nor starts a voice. *)

val clip : bulletin -> Radio_bulletins_clip.t

val record :
  t -> Radio_store.Database.t -> request ->
  load:(unit -> (Radio_station.Config.t, string) result) ->
  now:(unit -> float) -> (bool, string) result
(** Call outside the clock transaction only when the clock would use a
    bulletin. [load] reads the settings file. Check the current channel,
    script, author, words and voice before each attempt and again after
    recording, without holding a database lock during synthesis. [true]
    means that a recording was made available to a future tick. A failed
    recheck returns an error and leaves the request eligible for retry. *)

val started :
  t -> Radio_store.Database.writing -> Radio_station.Config.t -> bulletin ->
  piece:string -> at:float -> (unit, string) result
(** In the same transaction as starting this station spot. Any changed
    story, competing claim, replaced recording or different piece fails
    the transaction. *)
