(** Export one revision of a published artifact as a file.

    The container receives the page a shared link shows and the pictures it
    names. Nothing is stored: the revision never changes, so asking again gives
    the same document. *)

type error =
  | No_table  (** A workbook was asked for and the page has no table. *)
  | Input_unavailable
      (** A stored picture could not be read, or the input could not be packed.
          The log says which. *)
  | Refused of Document_renderer.refusal
  | Unavailable of Document_renderer.unavailable

val export :
  ?runner:Document_renderer.runner ->
  base_path:string ->
  format:Page_export_format.t ->
  page:string ->
  media_refs:Agent_core_sha256.t list ->
  unit ->
  (string, error) result
(** [page] is the whole HTML document. A picture that the store does not hold is
    left out, and the document shows its alternative text, as the page does. *)

val filename : title:string -> id:string -> revision:int -> Page_export_format.t -> string
