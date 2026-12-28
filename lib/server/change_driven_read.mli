(** One worker that reads a source at the start and again when the source
    changes. It has no period: a source that does not change is not read. *)

type failure =
  | Timed_out of { after_s : float }
  | Raised of exn

val start :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  label:string ->
  timeout_s:float ->
  spacing_s:float ->
  changes:Change_signal.t ->
  next_deadline:('a -> float option) ->
  on_failure:(failure -> unit) ->
  read:(unit -> 'a) ->
  on_result:('a -> unit) ->
  unit
(** [read] runs once at the start, then after each announcement on [changes],
    one read at a time. Changes announced during a read are answered by one
    more read after it. [on_result] gets each value.

    A read that a change asks for starts no sooner than [spacing_s] after the
    previous read of that kind started, so a burst costs one read. A change
    that comes later than that is read at once.

    [next_deadline value] is when [value] stops being true with no change
    announced, in [clock]'s Unix time. The source is read again then, once;
    that read says the next deadline. [None] waits for a change only.

    A read that runs longer than [timeout_s] is cancelled. A read that times
    out or raises, and an [on_result] that raises, is a failure: [on_failure]
    is told, and the source is read again after {!Server_observation_retry}'s
    delay. A change or the deadline already found can bring that read
    forward. An exception from [on_failure] is logged and changes nothing.

    Install what announces on [changes] before starting the worker, so that no
    change is missed between the first read and the subscription. The worker
    is a daemon of [sw]: it ends with the switch and does not keep it open. *)
