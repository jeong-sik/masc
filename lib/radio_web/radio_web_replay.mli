(** Public access to the voices that actually aired. *)

type t

val with_archive :
  state:string -> mono:_ Eio.Time.Mono.t -> config:(unit -> Radio_station.Config.t) ->
  now:(unit -> float) -> warn:(string -> unit) -> notes:Radio_store.Notes.t option ->
  (t -> ('a, string) result) -> ('a, string) result
(** Open after the station has initialized its file. Run the server,
    including its connections, within the supplied callback. *)

val page : t -> string list -> Radio_web_server.page
(** The programme index, an airing's transcript with songs marked in
    order, and GET/HEAD of a retained voice. Never serves music files. *)

val listing :
  Radio_store.Replay.t -> now:float -> channel:string -> (Yojson.Safe.t, string) result
(** The host supplies an enabled channel and its own fallback for an
    absent or empty title. An absent title is JSON null. *)

val transcript :
  Radio_store.Replay.t -> now:float -> channel:string -> programme:string ->
  (Yojson.Safe.t option, string) result
(** [None] means no retained public speech. The host gets the public
    items without covers and a private [videos] map for cover lookup.
    Only matching broadcast credits in this snapshot can supply video
    ids. Never forward this map to the listener. *)
