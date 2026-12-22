(** Layer 3's daemon fiber (RFC the-registry-knows-who-reads-each-field §3.4):
    it runs one {!Graphql_hive_usage_reporter}, sends a batch every interval,
    and sends one more when the server asks for it on the way down.

    The last send runs while the server's switch is alive. The HTTP
    connection pool belongs to that switch, whoever asked first, so once the
    switch is cancelled no request goes out. *)

type t

type ended =
  | Shut_down  (** the switch ended, as when the server stops *)
  | Died of Graphql_hive_fiber.ended  (** nothing sends until the process restarts *)

val start :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  interval_seconds:float ->
  on_mode:('stamp Graphql_hive_usage_reporter.mode -> unit) ->
  on_end:(ended -> not_sent:int -> unit) ->
  ('item, 'stamp) Graphql_hive_usage_reporter.t ->
  t
(** Forks the fiber on [sw]. [on_mode] hears what
    {!Graphql_hive_usage_reporter.tick} returns. [on_end] runs once, however
    the fiber ends, with {!Graphql_hive_usage_reporter.buffered} at that
    moment: records added after the last send count too. *)

val send_last : t -> unit
(** Asks the fiber for {!Graphql_hive_usage_reporter.shutdown} and waits until
    it is over. The fiber finishes the send it is in first, so two sends never
    share the batch being sent. After the last send the fiber sends nothing
    more; a second call finds it done. Returns at once when the fiber has
    ended.

    Cancelling the caller, as a timeout does, ends the wait and not the send:
    the send goes on until it is answered or [sw] ends. *)
