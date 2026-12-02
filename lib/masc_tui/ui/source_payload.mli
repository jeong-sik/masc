(** A tool payload that names a file and carries some of its text: a [Read]
    result, a [Write] input, an [Edit] input.

    Read from the payload's own fields, never from the tool's name, so the
    file's language comes from the path the payload names. *)

module Theme = Masc_tui_core.Theme
module Color = Masc_tui_term.Color

type t =
  | File_text of { path : string; first_line : int option; text : string }
      (** [first_line] is the 1-based line [text] starts at when the payload
          says so (a [Read] result's [offset]). A [Write] input does not, so
          its rows carry no line numbers. *)
  | File_edit of { path : string; old_text : string; new_text : string }

val of_json : Yojson.Safe.t -> (t * Yojson.Safe.t) option
(** [Some (source, rest)] for an object holding a string path ([file_path] or
    [path]) and either string [old_string] and [new_string] or a non-empty
    string [content]. [rest] is the same object without those text fields, in
    the original order, so a caller still shows every other field. [None] for
    any other value: an empty [content] has no rows to show, so the payload
    keeps its [content] field. *)

val display_lines :
  theme:Theme.t -> width:int -> bg:Color.t -> t -> Markdown.rendered_line list
(** Code rows lexed in the language that owns the path's extension, plain
    where none does, with a line-number gutter when [first_line] is known.
    A file's final newline ends its last row. An edit is drawn as its removed
    rows, then its added rows; a newline at the end of either side is part of
    the change and shows as an empty row. A row longer than [width] wraps
    under its gutter. *)
