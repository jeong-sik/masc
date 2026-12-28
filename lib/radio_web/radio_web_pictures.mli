(** A station's retained artwork. No page request starts a download. *)

type t

val create :
  mono:_ Eio.Time.Mono.t -> now:(unit -> float) -> warn:(string -> unit) ->
  Radio_store.Notes.t option -> t
(** Share the per-client minute limit across all artwork on this station.
    [now] is the station clock used to date the answers. *)

val path : string -> (string, string) result
(** The local address of a picture key. *)

val page : t -> string list -> Radio_web_server.page
(** Serve GET and HEAD for an unexpired picture. A browser may keep
    the bytes for at most one day and never past expiry. *)
