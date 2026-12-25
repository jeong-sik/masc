(* Closed sum type for persistence read-drop reason.

   See [.mli] for the public contract. This file holds the type
   definition and the wire-format serialisation chosen to be
   byte-for-byte compatible with the [string] constants
   [Core.Safe_ops] used before it took [t].

   [Concurrent_removal] and [Transient_fd_pressure] are typed surfaces
   for the two operational causes measured on 2026-05-19 (TOCTOU race
   between [list_dir] and delete-then-replace writers, and
   [ENFILE]/[EMFILE] FD pressure). *)

type t =
  | List_dir_error
  | Entry_load_error
  | Invalid_payload
  | Json_syntax_error
  | Lock_contention
  | Schema_version_mismatch
  | Decompression_error
  | Path_normalization_error
  | Stat_error
  | Concurrent_removal
  | Transient_fd_pressure
  | Tail_partial_write
      (* The last line of an append-only file was still being written when
         the reader reached it. Not data loss; the reader skips to the
         previous complete line and the next read sees the row whole. *)
  | Other of string

let to_wire = function
  | List_dir_error -> "list_dir_error"
  | Entry_load_error -> "entry_load_error"
  | Invalid_payload -> "invalid_payload"
  | Json_syntax_error -> "json_syntax_error"
  | Lock_contention -> "lock_contention"
  | Schema_version_mismatch -> "schema_version_mismatch"
  | Decompression_error -> "decompression_error"
  | Path_normalization_error -> "path_normalization_error"
  | Stat_error -> "stat_error"
  | Concurrent_removal -> "concurrent_removal"
  | Transient_fd_pressure -> "transient_fd_pressure"
  | Tail_partial_write -> "tail_partial_write"
  | Other s -> s
;;
