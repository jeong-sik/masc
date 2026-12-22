(** A review sees the visible answer and descriptions, never a Discord
    destination, upload body, filename, stored file identifier or playback URL. *)
type part

val embed : Discord_rest_client.embed -> part
val file : media_type:string -> bytes:int -> description:string option -> part
val audio : message_text:string -> part
val unavailable : part

val release :
  (draft:string -> (unit, string) result) ->
  text:string -> parts:part list -> private_refs:string list -> (unit, Discord_rest_client.error) result
(** Empty deliveries need no release. A refusal or exception closes the
    gate without copying a reviewer response into a transport diagnostic.
    Cancellation propagates. *)
