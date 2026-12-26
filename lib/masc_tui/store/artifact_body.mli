(** The body of a published artifact as terminal rows.

    What draws the body, limits its scroll and searches it all take the same
    rows, so the last row can be reached and a match is where it is drawn. *)

open Masc_tui_core
open Masc_tui_protocol

type row =
  | Html of Masc_tui_ui.Html_doc.rendered_line
  | Markdown of Masc_tui_ui.Markdown.rendered_line
  | Plain of {
      gutter : string;  (** The line number before [text], or its blank width. *)
      continues : bool;  (** The rest of a line too wide for one row. *)
      text : string;
    }

val rows :
  theme:Theme.t ->
  lang:Say.lang ->
  width:int ->
  Knowledge_state.t ->
  Wire_artifacts.artifact_entry ->
  row list
(** The rows of the body that was read for the entry, in the view that is
    chosen: a page, prose or indented JSON as a document, or the source with
    line numbers. Empty while no body was read, and for a blank one. *)

type history_row = Heading of string | Entry of string

val history :
  lang:Say.lang ->
  published:bool ->
  Knowledge_state.t ->
  Wire_artifacts.artifact_entry ->
  history_row list
(** What stands under the body that was read: the revisions of the entry. For
    one without any, the published artifacts when [published]. *)

val total_rows : row list -> history_row list -> int
(** The body and its history, with a blank row between them. *)

val matches : query:string -> row list -> int list
(** The rows a match starts in, ignoring ASCII case and the space around
    [query]. A blank [query] matches nothing. *)

type search = private {
  query : string;
  found : int list;  (** As {!matches}. *)
  position : int;  (** Which of [found] is the current one, from 0. *)
  row : int option;  (** The current one. [None] when nothing was found. *)
}

val search : query:string -> position:int -> row list -> search option
(** [None] for a blank [query]. [position] is brought within what was found. *)
