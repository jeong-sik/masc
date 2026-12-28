(** The station's shared connection to the music catalogues. *)

val create :
  Eio_unix.Stdenv.base -> origin:string -> apple_token:string option ->
  spotify_toml:string option -> yt_dlp:string option -> warn:(string -> unit) ->
  Radio_search.Services.t
(** Construct once in the station domain. Pass the same value to the
    presenter, the listener and configuration reload. [origin] is the
    receiver's configured origin, or the station's outlet without a receiver.
    An empty origin disables Apple Music. Each service reads its private
    file on demand. [yt_dlp] is the installed executable, if enabled.
    Search inside the station's [Masc_http_client.with_scoped_pool].
    Construction itself reads no credentials and contacts no service. *)
