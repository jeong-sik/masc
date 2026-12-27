(** The editor's private calendar. One object and one off-air reader
    per station. No material or recording paths enter a notice. *)

type t

type settings = {
  station : Radio_station.Config.t;
  current : bool;
  outputs : string list;
}
(** The settings file, its read status and the installed outputs. *)

val create : Radio_sounds.Reel.t -> t

val refresh :
  t -> Radio_store.Database.t -> settings:(unit -> (settings, string) result) ->
  now:(unit -> float) -> (bool, string) result
(** Run outside a transaction. [settings] reads a nonblocking snapshot.
    Each reader resolves temporary channels in its own transaction.
    Before the first [Reel.refresh] attempt, do not publish and hold
    existing notices. A new receipt or a restored line can reschedule a
    delivery without rebuilding the forecast. File checks and projection
    run outside both transactions. Publish after commit.
    [true] asks the caller to wake the sender. *)

val check : t -> Radio_newsroom_desk.check_owner
(** Retain an intended notice while the roster or forecast is
    unavailable. Require its original recipient, line, edition and
    predecessor when the sender reserves it. *)

val status :
  t -> Radio_store.Clock.context -> current:bool -> reader:Radio_sounds.Preview.reader ->
  ((string * Yojson.Safe.t) list, string) result

type overview = private { ready : bool; calendar : Yojson.Safe.t }

val overview :
  t -> Radio_store.Clock.context -> current:bool -> reader:Radio_sounds.Preview.reader -> outputs:string list ->
  (overview, string) result
(** Current playable copies for everyone. The assigned editor and
    forward calendar only appear for authorized readers with fresh
    settings. The report never validates, repairs or publishes files. *)

val page :
  t -> Radio_store.Clock.context -> current:bool -> reader:Radio_sounds.Preview.reader ->
  month:string -> offset:int -> limit:int -> edition:string option ->
  (Yojson.Safe.t, Radio_store.Command.trouble) result
(** Resolve the reader from the authenticated host connection. *)
