(** What a listener does on the station's page: looks for a song, asks for one,
    presses a button, and says that the page plays. *)

type station = {
  records : Radio_store.Database.t;
  services : Radio_search.Services.t;
  config : unit -> Radio_station.Config.t;
  outputs : unit -> string list;  (** The lines to the presenters that Patchbay has. None: it has not said yet. *)
  wake : unit -> unit;  (** A signal waits to be sent. *)
  now : unit -> float;
  warn : string -> unit;
}

type t

val create : ?notes:Radio_store.Notes.t -> mono:_ Eio.Time.Mono.t -> station -> Radio_web_live.t -> t
(** The limits count by [mono]. The optional shelf supplies only already collected material. *)

val tally : t -> Radio_store.Tally.t
(** Use this same tally to sample listener hours and to answer
    the station's private listener report. *)

val record : Radio_store.Tally.t -> Yojson.Safe.t -> (Radio_store.Tally.outcome, string) result
(** Check an untrusted report against the receiver's enabled channels. *)

val page : t -> string list -> Radio_web_server.page
(** [/playlist], [/notes/:segment], [/notes/pictures/:key], [/scripts],
    [/discover], [/request], [/request/status], [/react] and [/listening].
    A request is written together with the signal that tells the presenter of it.
    Reading its status does neither. The last page is there only while the station counts its listeners. *)
