(** A message's name belongs to the reference. The backing store
    deduplicates by bytes and may remember a different upload's name.
    [None] uses the store name for an unnamed dashboard reference.
    Connectors supply their own name or platform file ID. *)
val of_meta :
  name:string option -> Attachment_store.meta -> Keeper_chat_types.attachment

val visible_fields :
  include_handle:bool -> Keeper_chat_types.attachment ->
  (string * Yojson.Safe.t) list
(** Public descriptors only. Include a canonical store handle when the
    caller has established permission for this upload. Never project [data]. *)

val stored_sha256 : Keeper_chat_types.attachment -> Agent_core_sha256.t option
(** The stored file a message's attachment names: its own id, or the
    attachment route its data points at. [None] for a payload the message
    carries itself. *)

val read_diagnostic : Attachment_store.get_error -> string
(** Operator diagnosis without bytes quoted by a sidecar decoder. *)

val verified_meta :
  store:Attachment_store.t ->
  keeper:string ->
  sha256:Agent_core_sha256.t ->
  Keeper_chat_types.attachment ->
  (Attachment_store.meta, string) result
(** Check read access, media kind, MIME type and size before using the
    stored file or producing a derivative of that same file. *)

val restore :
  store:Attachment_store.t ->
  keeper:string ->
  sha256:Agent_core_sha256.t ->
  Keeper_chat_types.attachment ->
  (Keeper_chat_types.attachment, string) result
(** Restore a previously accepted reference to the file [sha256] from this store.
    Verify the recorded kind, MIME type and byte count. The normal input
    decoder loads bytes once, keeping videos as references. *)
