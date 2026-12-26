(** Text inside a paragraph, a heading or a table cell: marks, links and what
    the server found embedded in it. *)

module Style = Masc_tui_term.Style
module Theme = Masc_tui_core.Theme

type embed_image = { label : string; path : string; rows : int; fallback : string }

type embed_shown =
  | Embed_link of { label : string; uri : string }
  | Embed_image of embed_image
  | Embed_audio of { label : string; attachment : string }
  | Embed_video of { label : string; attachment : string; poster : embed_image option }
  | Embed_midi of { label : string; attachment : string }
  | Embed_youtube of { video_id : string; start_s : int option; label : string option }
  | Embed_document of {
      label : string;
      attachment : string;
      format_badge : string;
      preview : embed_image option;
    }
  | Embed_note of string

type embed = { raw : string; shown : embed_shown }
(** {!Markdown} says what each of these is. *)

val rows :
  source:Markdown_source.t ->
  theme:Theme.t ->
  osc8:bool ->
  embeds:embed list ->
  base:Style.t ->
  Cmarkit.Inline.t ->
  Markdown_line.span list list
(** One list of spans for each line break in the text, before any wrapping.
    Without [osc8] the target of a link follows it in brackets. *)

val alone : source:Markdown_source.t -> embeds:embed list -> Cmarkit.Inline.t -> embed_image option
(** The image with rows of its own, when the text is that embed and no more. *)
