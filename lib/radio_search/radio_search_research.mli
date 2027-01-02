(** Background collection for a station. Create one reader and give
    its queue to the search and presenter services. *)

type t

type picture_failure = Too_large of { status : int } | No_reply
type fetch_picture = most:int -> string -> (Radio_search_services.reply, picture_failure) result
(** A public GET bounded by the shelf's picture limit. Preserve the HTTP
    status when the body is too large to retain. *)

val create :
  Radio_store.Notes.t -> mono:_ Eio.Time.Mono.t -> language:(unit -> string) ->
  send:Radio_search_services.send -> fetch_picture:fetch_picture -> t
(** Both transports use a bounded GET with an eight second timeout.
    Neither may follow redirects or attach station credentials. *)

val queue : t -> Radio_search_lookups.t

val collect :
  t -> Radio_store.Notes.t -> now:float -> Radio_store.Cards.song -> Radio_search_lookups.outcome
(** Collect one song on the shelf supplied to [create]. Return the earliest
    expiry of the answers used. A failed lookup leaves each completed answer
    available and the missing answers open for a later attempt. *)

val run :
  t -> Radio_store.Database.t -> clock:_ Eio.Time.clock -> now:(unit -> float) ->
  report:(string -> unit) -> (unit, string) result
(** Run the queue until cancelled. Each answer has its own transaction.
    No transaction or station write lock spans a service request. *)
