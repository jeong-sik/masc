(** Export one revision of a published artifact as a file.

    The container receives the page a shared link shows and the pictures it
    names. Nothing is stored: the revision never changes, so asking again gives
    the same document. *)

type page =
  { html : string  (** The whole HTML document. *)
  ; media_refs : Agent_core_sha256.t list
  }

type may_read =
  Attachment_store.t
  -> Attachment_store.meta
  -> (bool, Attachment_store.get_error) result
(** Whether the one who asks may read this attachment. Reading an artifact does
    not open the pictures it names. *)

type error =
  | No_table  (** A workbook was asked for and the page has no table. *)
  | Input_too_large
      (** The page and its pictures weigh more than
          {!Document_renderer.page_input_max_bytes}. *)
  | Input_unavailable
      (** The page or a stored picture could not be read, or the input could
          not be packed. The log says which. *)
  | Refused of Document_renderer.refusal
  | Unavailable of Document_renderer.unavailable

val input_unavailable : string -> error
(** Log the cause and give the error that does not name it. *)

val export :
  ?runner:Document_renderer.runner ->
  may_read:may_read ->
  base_path:string ->
  format:Page_export_format.t ->
  page:(unit -> (page, error) result) ->
  unit ->
  (string, error) result
(** [page] is read when the turn of this request comes, and once before that for
    a workbook. A request that waits holds neither the page nor its pictures.

    A picture that the store does not hold or [may_read] refuses is left out,
    and the document says so in its place. *)

val filename : title:string -> id:string -> revision:int -> Page_export_format.t -> string
