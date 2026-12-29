(** An uploaded Discord file, listed in the message or represented only
    by an unfurled media item. Keep the expiring URL inside this module
    until an authorized, fresh read of the original message.

    @see <https://docs.discord.com/developers/resources/message#message-object> Message
    @see <https://docs.discord.com/developers/components/reference#unfurled-media-item> Media *)

type metadata =
  { ia_id : string
  ; ia_filename : string
  ; ia_size : int option
  ; ia_content_type : string option }
(** An absent size or content type has not been supplied by Discord. *)

type t
val metadata : t -> metadata
val display_name : t -> string option
(** A single display name. Paths and URLs have no name to expose. *)
val description : t -> string option
(** [None] when no attachment caption is available. *)

val listed : Yojson.Safe.t -> t option
(** [None] for hidden or malformed attachment entries. *)

val covered_id : Yojson.Safe.t -> string option
(** ID for an attachment hidden behind a spoiler. Excludes thread grid
    thumbnails and malformed entries. Only the count is shown. *)

val in_component :
  channel_id:string -> ?file:Yojson.Safe.t -> Yojson.Safe.t -> t option
(** A visible media item with an explicit [attachment_id], optionally the
    child of a File block. [None] for remote media or a URL outside the
    recorded attachment. *)

val merge_references : t -> t -> t option
(** Combine displays of one upload in the same message, keeping any
    declared length and content type. [None] if the declarations conflict. *)

type extent = Exact of int | Within_budget

val download : channel_id:string -> t -> (string * extent) option
(** [None] for invalid coordinates or lengths. [Within_budget] is reserved
    for a component whose wire schema does not require a byte count. *)
