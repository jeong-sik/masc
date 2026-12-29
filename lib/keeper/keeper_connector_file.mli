(** A turn's inbound-file rules. A declared type sets a download
    ceiling. The bytes decide which budget the file actually spends. *)
type budget
val full_budget : unit -> budget
val capped : max_bytes:int -> budget

type kind = Attachment_store.media_kind = Image | Audio | Video | Document
val left_for : budget -> kind -> int
val expected : string option -> kind option
(** [None] means the declared format is unsuitable as model input. *)

type source = Original of kind | Preview
(** A preview must verify as an image. An original of unspecified type
    downloads within the document limit and spends its actual kind. *)

val store :
  store:Attachment_store.t ->
  budget:budget ->
  source:source ->
  retention:Attachment_store.retention ->
  created_by:string ->
  ?declared_mime:string ->
  ?filename:string ->
  string ->
  (Attachment_store.meta, Attachment_store.put_error) result
(** One store verification for the declared and observed size limits,
    format, and retained metadata. Opaque captures cannot stand in for
    model input. *)

val collect :
  budget:budget ->
  kind:('input -> kind) ->
  read:(budget -> 'input -> 'source * (Keeper_chat_store.attachment, 'failure) result) ->
  duplicate:('source -> 'failure) ->
  'input list ->
  Keeper_chat_store.attachment list * ('source * 'failure) list
(** Read larger media last under the shared deadline. Return successes
    and failures in upload order, keeping the first name for each content
    ID and charging its bytes once. *)

val accepted_files :
  admitted:Keeper_chat_operation_payload.connector_attachment list ->
  Keeper_chat_store.attachment list ->
  ((Agent_core_sha256.t * Keeper_chat_store.attachment) list, string) result
(** The files of an accepted message with the stored file each one names. Each
    consumes one admission, carries a canonical {!Attachment_store} ID, and must
    match a supported media format. *)
