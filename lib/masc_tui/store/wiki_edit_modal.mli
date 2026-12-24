(** The form that edits the Wiki page in front. *)

open Masc_tui_protocol

val is_viewing_wiki_slug : slug:string -> Model.t -> bool
(** [true] when no overlay is open and the user is currently viewing [slug]
    in the Knowledge Wiki tab. *)

val open_wiki_edit_modal_for_detail :
  Wire_wiki.wiki_page_detail -> Model.t -> Model.t
(** Open the inline Wiki edit modal seeded with [detail], recording [detail]
    as [knowledge.wiki_edit_base] and clearing any pending wiki edit slug. *)
