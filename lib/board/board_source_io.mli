(** The transactions of one Board source's file. [None] is production; a store
    built for a test carries the seam its descriptors are settled through. *)

type io = Fs_compat.private_jsonl_transaction_io_for_testing option

val read :
  io -> string -> (Fs_compat.private_jsonl_read, Fs_compat.private_jsonl_transaction_error) result
(** The whole file. *)

val append :
  io ->
  string ->
  expected:Fs_compat.private_jsonl_snapshot ->
  string ->
  (Fs_compat.private_jsonl_snapshot, Fs_compat.private_jsonl_transaction_error) result

val rewrite :
  io ->
  string ->
  expected:Fs_compat.private_jsonl_snapshot ->
  string ->
  (Fs_compat.Private_jsonl_cursor.t, Fs_compat.private_jsonl_transaction_error) result

val append_at_version :
  io ->
  string ->
  expected:Fs_compat.Private_jsonl_version.t ->
  string ->
  (Fs_compat.Private_jsonl_version.t, Fs_compat.private_jsonl_transaction_error) result
(** As {!append}, for a file whose bytes the store does not keep. *)

val rewrite_at_version :
  io ->
  string ->
  expected:Fs_compat.Private_jsonl_version.t ->
  (string -> string) ->
  (Fs_compat.Private_jsonl_version.t, Fs_compat.private_jsonl_transaction_error) result
(** As {!rewrite}, with the new text made from the file's own bytes. *)

val guard :
  io ->
  string ->
  expected:Fs_compat.private_jsonl_expected ->
  f:(unit -> 'a) ->
  'a Fs_compat.private_jsonl_guard_result
(** Run [f] under the file's lock while it still is [expected]. *)
