(** Rich payload of one selected attempt. Nothing is posted before
    settlement, and the next attempt starts with an empty payload. *)
type t

type destination =
  { base_path : string
  ; keeper_name : string }

type write =
  | Embed of Discord_rest_client.embed
  | Audio_link of string
  | Upload of Discord_rest_client.upload * Discord_rest_client.upload list
  | Refused of Discord_rest_client.error

val create : ?destination:destination -> ?base_url:string -> unit -> t
val image : t -> url:string -> caption:string option -> unit
val attachment : t -> attachment_id:string -> caption:string option -> unit
val generated : t -> media_type:string -> media_ref:string -> unit
val audio : t -> token:string -> message_text:string -> duration_sec:float option -> unit
val embed : t -> Discord_rest_client.embed -> unit
type pending = { embeds : int; uploads : int }

val pending : t -> pending option
(** Count the withheld payload without reading or sending any file. *)

val finish : t -> write list
