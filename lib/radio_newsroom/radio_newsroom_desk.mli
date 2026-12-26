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

val may_go : t -> Radio_store.Signal.kept -> at:float -> (bool, string) result
(** Whether this alert of the desk is still right, now that its turn has come.
    When it is not, it waits, or it is stopped. Then somebody else hears of the
    news that nobody has decided yet. [true] for any other signal: the desk does
    not judge it. For a station that plays. *)
