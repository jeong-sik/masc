(** A message's name belongs to the reference. The backing store
    deduplicates by bytes and may remember a different upload's name.
    [None] uses the store name for an unnamed dashboard reference.
    Connectors supply their own name or platform file ID. *)
val of_meta :
  name:string option -> Attachment_store.meta -> Keeper_chat_types.attachment

val read_diagnostic : Attachment_store.get_error -> string
(** Operator diagnosis without an invalid ID or bytes quoted by a sidecar decoder. *)

val restore :
  store:Attachment_store.t ->
  keeper:string ->
  Keeper_chat_types.attachment ->
  (Keeper_chat_types.attachment, string) result
(** Restore a previously accepted canonical reference from this store.
    Verify the recorded kind, MIME type and byte count. The normal input
    decoder loads bytes once, keeping videos as references. *)
