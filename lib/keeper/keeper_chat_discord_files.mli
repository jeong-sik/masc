(** The embeds and files that follow the text of a reply, and the word to the
    channel when some of them are missing. *)

type t

val create :
  calls:Keeper_chat_discord_calls.t ->
  receipt:Keeper_chat_discord_receipt.t ->
  on_upload:(Connector_upload.t -> unit) ->
  t

val send :
  t ->
  answer:Ids.Turn_ref.t option ->
  media_only:bool ->
  Keeper_chat_discord_media.write list ->
  (unit, Discord_rest_client.error) result
(** Send every one in order, and return the first failure that counts against
    the reply. [media_only]: the reply has no text, so each of them is part of
    the answer. A table whose file Discord refuses follows as text. An
    interruption reports the rest as not sent, and the reply with [answer]. *)

val withhold : t -> media_only:bool -> Keeper_chat_discord_media.write list -> unit
(** Report every one as not sent. *)

val settle :
  t ->
  reviewed:bool ->
  media_only:bool ->
  (unit, Discord_rest_client.error) result ->
  (unit, Discord_rest_client.error) result
(** The result of the delivery, once the channel was told how many files are
    missing ({!Keeper_chat_left_out.settle}). A supplementary file counts as a
    failure only when it could not be told. *)
