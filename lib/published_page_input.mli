(** A published page and the pictures it names, packed for the browser in the
    document renderer. *)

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
  | Too_large
      (** The page and its pictures weigh more than
          {!Document_renderer.page_input_max_bytes}. *)
  | Unreadable
      (** A stored picture could not be read, or the input could not be packed.
          The log says which. *)

val tar : may_read:may_read -> base_path:string -> page -> (string, error) result
(** A picture that the store does not hold or [may_read] refuses is left out. *)
