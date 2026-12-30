(** Pending Slack Web API reads of one directory of one app opening.
    Only the lookup and its cache update belong to the app. Each event
    waits independently and makes its own access decision afterwards. *)

type 'a t

val create : sw:Eio.Switch.t -> 'a t

val read : 'a t -> key:string -> (unit -> 'a) -> 'a
(** Concurrent callers with the same key share one result. Cancelling a
    waiter leaves the lookup running on the app switch. A completed read
    leaves the table even on failure. Never capture an event in [read]. *)
