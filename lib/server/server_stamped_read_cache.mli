(** Values read from files, each kept in this process with the stamp its source
    had when it was read. *)

type 'value t

val create : max_entries:int -> ttl_s:float -> 'value t
(** Holds at most [max_entries] values, the oldest dropped first, and none for
    longer than [ttl_s] seconds. *)

val read :
  'value t ->
  key:string ->
  stamp:(unit -> string option) ->
  ?settled:('value -> bool) ->
  (unit -> ('value, 'error) result) ->
  ('value, 'error) result
(** [read cache ~key ~stamp source] is the value kept for [key] while [stamp ()]
    answers what it answered when that value was read. Otherwise it runs
    [source], and keeps its value only when the stamp is the same before and
    after, so a value read while its source changed is not kept. A source
    without a stamp is read every time. [settled] refuses a value that can
    change although its source does not. An error is never kept. *)
