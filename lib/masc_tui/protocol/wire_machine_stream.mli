(** Workspace machine screen publications as consumed by the TUI. *)

type source = Dos | Msx

val source_of_addon_id : string -> source option
val label : source -> string
val path : source -> string

val screen_path : source -> string
(** [GET /api/v1/lane-addons/live/screen.png]: the machine's current screen
    as its PNG file (#49804). A frame event names the screen; it carries no
    pixels. *)

type subscription = { source : source; id : int }
(** [id] is local to the TUI. It fences deliveries from a closed view even
    when the same machine is opened again in the same workspace epoch. *)

val equal_subscription : subscription -> subscription -> bool

type frame = {
  change_count : int;
  incarnation : string;
}
(** A changed screen the stream announced. Its picture is read from
    {!screen_path}. *)

type publication =
  | Frame of frame
  | No_machine
  | Unavailable

val decode_screen : string -> (Masc_tui_term.Png_decode.rgba_image, string) result
(** Decodes the bytes {!screen_path} answered, within {!Masc_tui_term.Png_decode}'s
    default pixel bound. *)

val is_publication_event : string option -> bool
val is_access_refusal : Masc_tui_core.Health.source_freshness -> bool
(** A rejected credential or stream scope clears the view's cached publication. *)

val decode_event :
  source:source -> name:string option -> data:string ->
  (publication option, string) result
(** An unrelated event returns [Ok None]. A frame must match the subscribed
    source and name a PNG screen. *)
