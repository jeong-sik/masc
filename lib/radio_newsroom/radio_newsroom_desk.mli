(** The news desk. Every quarter of an hour it asks the publishers for the feeds
    that the channels take, and keeps what is new as leads. Whoever presents a
    channel hears of its new leads. The news editor hears of them too, and of a
    feed that does not answer. *)

type station = {
  records : Radio_store.Database.t;
  config : unit -> Radio_station.Config.t;
  current : unit -> bool;
      (** Whether [config] is what the operator has now. While the file cannot
          be read the station goes on with the one before. *)
  outputs : unit -> string list;  (** That Patchbay has wired. *)
  cancel : Radio_store.Story.cancels;  (** Takes a piece off the playout. *)
  withdraw : Radio_store.Story.cancels;  (** Takes the script of a story off the desk. *)
  wake : unit -> unit;  (** There is something new to send. *)
  now : unit -> float;
  warn : string -> unit;
}

val interval : float
(** Seconds from one round of the publishers to the next. *)

type t

val create : station -> settings:string -> t
(** [settings] is the station's [news-feeds.json]. *)

val look :
  t -> fetch:(Radio_reports.Feeds.t -> (Radio_reports.Articles.t list, string) result) -> (unit, string) result
(** Lets go of the feeds that no channel takes any more, and asks the publishers
    when it is time. They are asked at once after a change of the feeds, of the
    programme, of who presents and of the news editor. *)

val settings_error : t -> string option
(** The last rejected feed configuration, until one is accepted. A rejection
    suspends intake and preserves leads. A valid empty selection withdraws them. *)

val pause : t -> float
(** Seconds until the next {!look}. *)

(** The last time that the publishers of a channel were asked while somebody
    presented it. *)
type check = {
  at : float;
  answered : string list;  (** The feeds, by their ids. *)
  silent : string list;
  fresh : int;  (** Leads that nobody had seen before. *)
  disputed : int;  (** Addresses whose copies differ. *)
}

val checked : t -> string -> check option

val checked_for : t -> channel:string -> feeds:Radio_store.Story.feeds -> check option
(** Only show a refresh for the selection being reported. *)

val sources_at : string -> Radio_store.Story.feeds
(** The current selection in the station's [news-feeds.json]. *)

val sources : t -> Radio_store.Story.feeds
(** Read the publisher selection once before opening the station snapshot.
    A rejected file cannot supply a credit for today's bulletin. *)

val today :
  Radio_store.Database.t -> Radio_store.Clock.context -> feeds:Radio_store.Story.feeds ->
  (Yojson.Safe.t, string) result
(** Inside that snapshot, report only completed broadcasts on this channel.
    The last song keeps the credit under which it aired. The bulletin must
    have been verified before broadcast and still be current and uncorrected.
    Reading the notes does not fetch any reports or advance the desk. *)

type decision =
  | Send  (** Current news, for this recipient. *)
  | Handled  (** Waiting, stopped, already handled or handed over. *)
  | Check_with_owner  (** Another desk must decide. No sending permission. *)

type assessment

val assess :
  t -> Radio_store.Database.writing -> config:Radio_station.Config.t -> Radio_store.Signal.kept ->
  at:float -> (assessment, string) result
(** Inspect the live row in the same transaction as a sender's reservation.
    [config] is the resolved lineup for this transaction, including any
    temporary channels. A different station connection is refused.
    Propagate [Error] out of the transaction. A replacement may have
    stopped the previous notice before creating its successor. *)

val decision : assessment -> decision
(** Only [Send] permits this news notice to leave. A damaged notice is
    deferred and returns [Handled] so the deferral can commit. *)

val publish : assessment -> unit
(** Once after commit, wake the sender for any replacement and report
    new defects. Discard an assessment after rollback. *)

val decide : t -> Radio_store.Signal.kept -> at:float -> (decision, string) result
(** Reads the current signal and station mode under the write lock. A malformed
    signal is deferred and identified in the returned error. The desk warns
    once per signal and defect until recovery, or until it restarts. *)

type check_owner =
  Radio_store.Database.t -> Radio_store.Clock.context -> Radio_store.Signal.kept ->
  outputs:string list -> current:bool -> (Radio_store.Recipients.decision, string) result

type desks = { calendar : check_owner; music : check_owner }

val unconfirmed :
  t -> sender:Radio_calls.Dispatch.t -> config:Radio_station.Config.t -> desks:desks ->
  heartbeat:float option -> Radio_store.Database.t -> at:float ->
  other:(Radio_store.Database.t -> Radio_store.Signal.kept -> (bool, string) result) ->
  (int, string) result
(** Count mismatched receipts of the station's sender in the caller's
    read transaction. Look up each waiting newsroom notice at its own
    desk. [other] checks the non-newsroom assignments in that same
    snapshot. Neither path may move a deadline or contact a replacement. *)

val reserve :
  t -> config:Radio_station.Config.t -> desks:desks -> heartbeat:float option -> Radio_calls.Line.inspect
(** For the sender's final check of a due newsroom notice. Run inside
    the station's reservation transaction, after resolving the current
    channels. [calendar] and [music] inspect only their own requests in
    that same transaction. The station's settings and output callbacks
    must return the current nonblocking snapshot. Propagate any error
    to roll back the transaction. The sender publishes only on commit. *)
