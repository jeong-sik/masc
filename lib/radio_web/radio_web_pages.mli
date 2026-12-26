(** The pages that need only the settings of the station: the page a listener
    opens, live news of a channel, and the token for Apple's player. *)

type station = {
  config : unit -> Radio_station.Config.t;
  mode : unit -> (Radio_store.Mode.t, string) result;
  warn : string -> unit;
}

type t

val create :
  clock:_ Eio.Time.clock ->
  mono:_ Eio.Time.Mono.t ->
  station ->
  Radio_web_policy.t ->
  Radio_web_live.t ->
  (t, string) result
(** Refused when the program carries no page. The limits count by [mono], which
    nobody sets back. *)

val seconds : t -> float
(** By the same clock. *)

val page : t -> string list -> Radio_web_server.page

val channel : Radio_station.Config.t -> string option -> (Radio_station.Config.channel, string) result
(** The open channel that a page names, or the first open one when it names none. *)
