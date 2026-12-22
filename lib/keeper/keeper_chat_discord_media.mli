(** Rich payload of one selected attempt. The adapter sends these writes
    at [Run_finished] before reporting the delivery result. A new attempt
    starts with an empty payload. *)
type t

type destination =
  { base_path : string
  ; keeper_name : string }

type write =
  | Embed of Discord_rest_client.embed
  | Upload of Discord_rest_client.upload * Discord_rest_client.upload list
  | Refused of Discord_rest_client.error

val create : ?destination:destination -> ?base_url:string -> unit -> t
val image : t -> url:string -> caption:string option -> unit
val attachment : t -> attachment_id:string -> caption:string option -> unit
val generated : t -> media_type:string -> media_ref:string -> unit
val audio : t -> token:string -> message_text:string -> unit
val embed : t -> Discord_rest_client.embed -> unit
(** A text-derived image or link can only add a remote embed. It cannot
    authorize an upload of local bytes. *)

type pending = { embeds : int; uploads : int }

val has_files : t -> bool
(** At least one local file was eligible for delivery in this attempt. *)

val pending : t -> pending option
(** Count the withheld payload without reading or sending any file. *)

val finish : t -> write list
