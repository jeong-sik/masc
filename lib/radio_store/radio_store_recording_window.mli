(** Compare the same line at two instants, now and at its actual
    position in the playout queue. *)

type need =
  | Finish of float option
      (** Respect the programme end and any earlier publication deadline. *)
  | Conversation
      (** Another tick must fit before handover. *)
  | Introduction of { song : Radio_store_copy.song; requested : bool }
      (** Leave a tick for the transition. A listener request also needs
          the whole song. An offer retains its own deadline. *)

val duration : float -> float
(** The queue gives each voice at least one second. *)

val span : float -> (int, string) result
(** Positive duration in clock parts, rounded up with the same floor as [duration]. *)

val limit : float option -> (int option, string) result
(** A deadline in clock parts. Reject imprecise instants. *)

val song_fits :
  Radio_store_copy.song -> requested:bool -> start:int -> finish:int -> until:int option ->
  tick:float -> (bool, string) result
(** Recheck the actual selection span after the introduction has already
    passed its own transition check. An offer keeps its independent expiry. *)

val at_position :
  now:int -> start:int -> until:int option -> tick:float -> seconds:float option ->
  need -> (Radio_retakes_laws.capacity, string) result
(** Like [check], keeping a projected start and a deadline in clock parts.
    The tick and measured length are still in seconds. *)

val check :
  now:float -> start:float -> until:float option -> tick:float -> seconds:float option ->
  need -> (Radio_retakes_laws.capacity, string) result
(** Before synthesis, omit [seconds] to check only the minimum.
    A line can be too long only after measuring it and confirming
    that even an immediate start cannot fit. *)

val displaces :
  until:float option -> without:float -> with_reply:float -> (bool, string) result
(** Use the end of a requested song before and after moving a guest
    reply ahead of it. A song ending exactly on the boundary fits. *)
