type failure =
  | Binding_changed
  | Discord_unconfigured
  | Original_unavailable
  | Original_mismatch
  | Attachment_missing
  | Invalid_attachment
  | Unsupported_format
  | Duplicate_file of string
  | Store_unavailable
  | Byte_budget_exceeded
  | Download_failed
  | Deadline_exceeded

type file = private { id : string; name : string option }
(** [name] is absent unless this turn verified the visible upload on the
    current original message, including its Discord download origin. *)

type loaded = {
  files : Keeper_chat_store.attachment list;
  failures : (file * failure) list;
}

val warning : file * failure -> string
(** A single line for the Keeper. No download URL or storage error detail. *)

val load :
  base_path:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_name:string ->
  Keeper_chat_operation_payload.decoded_source ->
  loaded
(** Recover the exact attachment IDs that are still visible on the recorded
    Discord message under its current Keeper binding. Each success is a durable attachment
    reference. A component with no reported size is downloaded within the
    remaining budget. Failures carry an ID and public reason for the turn. *)

module For_testing : sig
  val resolve :
    base_path:string ->
    max_bytes:int ->
    is_bound:(unit -> bool) ->
    fetch_original:(unit -> (Yojson.Safe.t, failure) result) ->
    fetch_bytes:(max_bytes:int -> string -> (string, failure) result) ->
    channel_id:string ->
    message_id:string ->
    author_id:string ->
    requested:(string * Keeper_chat_operation_payload.discord_file_scope) list ->
    loaded
end
