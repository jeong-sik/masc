(** Workspace machine screen publications as consumed by the TUI. *)

type source = Dos | Msx

val source_of_addon_id : string -> source option
val label : source -> string
val path : source -> string

type subscription = { source : source; id : int }
(** [id] is local to the TUI. It fences deliveries from a closed view even
    when the same machine is opened again in the same workspace epoch. *)

val equal_subscription : subscription -> subscription -> bool

type frame = {
  change_count : int;
  incarnation : string;
  pixels : Masc_tui_term.Png_decode.rgba_image;
}

type publication =
  | Frame of frame
  | No_machine
  | Unavailable

val is_publication_event : string option -> bool
val is_access_refusal : Masc_tui_core.Health.source_freshness -> bool
(** A rejected credential or stream scope clears the view's cached publication. *)

val decode_event :
  source:source -> name:string option -> data:string ->
  (publication option, string) result
(** An unrelated event returns [Ok None]. A frame must match the subscribed
    source and contain a complete bounded RGB8 raster. *)
