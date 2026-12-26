(** Images, playable media and documents a transcript shows in place. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

val retained_image_height : model:Model.t -> keeper:string -> width:int -> int

val document_embeds_for_message :
  lang:Say.lang ->
  height:int ->
  document_pages:int Fleet_state.String_map.t ->
  content:string ->
  Wire_chat_history.retained_image list ->
  Markdown.embed list * Wire_chat_history.retained_image list
(** Partition rendition-capable [/api/v1/attachments/<id>] document attachments
    referenced as standalone CommonMark image paragraphs in [content]
    ({!Markdown_source.standalone_image_targets}) into {!Markdown.Embed_document}
    descriptors and remaining attachments to draw below the body, preventing
    both double previews and dropped previews. *)

val retained_image_rows :
  theme:Theme.t ->
  lang:Say.lang ->
  width:int ->
  height:int ->
  ?document_pages:int Fleet_state.String_map.t ->
  Wire_chat_history.retained_image list ->
  Markdown.rendered_line list

val collect_chat_images :
  model:Model.t -> keeper:string -> Wire_chat_history.retained_image list
(** All raster images across persisted history, live stream, and pending user
    transmissions for [keeper], deduplicated in transcript order. *)

val collect_chat_playable_media :
  model:Model.t -> keeper:string -> Wire_chat_history.retained_image list
(** All playable audio, MIDI, and video attachments across persisted history,
    live stream, and pending user transmissions for [keeper], deduplicated in
    chronological order. *)

val collect_chat_documents :
  model:Model.t -> keeper:string -> Wire_chat_history.retained_image list
(** All 9-format document attachments across persisted history, live stream,
    and pending user transmissions for [keeper], deduplicated in chronological
    order for [/page <n>]. *)

val retained_item_row_count : height:int -> Masc_tui_protocol.Wire_chat_history.retained_image -> int
