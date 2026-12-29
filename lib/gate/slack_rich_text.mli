(** Slack's four rich text row types and the visible part of their inline
    elements. A list contains sections. Preformatted content admits only
    text and links. The same grammar measures formatted table cells.
    https://docs.slack.dev/reference/block-kit/blocks/rich-text-block/
    https://docs.slack.dev/reference/block-kit/block-elements/rich-text-section-element/ *)

type style = private
  { bold : bool; italic : bool; strike : bool; code : bool
  ; underline : bool; highlight : bool; unlink : bool }

type content =
  | Literal of string
  | Link of { url : string; label : string option }
  | Mention of string
  | Unread of string

type span = private { content : content; style : style }

type row =
  | Section of span list
  | Quote of span list
  | Preformatted of { language : string option; spans : span list }
  | Listing of { ordered : bool; offset : int; indent : int; items : span list list }
  | Unread_row of string

val read : Yojson.Safe.t -> row list
(** Preserve readable siblings on receipt. Never infer an invalid list
    style or output an app's control payload as visible text. *)

val measure : path:string -> Yojson.Safe.t -> (int, string) result
(** Check an authored rich text block and count visible UTF-16 units for
    the shared table budget. Errors locate the offending field. *)
