(** The reader of a Keeper's image directory.

    An image is known by the SHA-256 of its raw bytes. A checkpoint persists
    only that digest and the bytes are reloaded on demand. New images go to
    [Attachment_store]; {!load} reads a file named by its digest under the
    image directory. *)

type load_error =
  | Missing_artifact of string
  | Hash_mismatch of string
  | Read_failed of string

val load_error_to_string : load_error -> string

val load : dir:string -> Agent_core_sha256.t -> (string, load_error) result
(** [load ~dir sha256] reads the bytes with this digest. Checks [dir] directly,
    falling back to [dir/frames] if present. [Error] (never a silent empty
    success) if the file is absent, or the stored bytes do not hash back to
    [sha256] (corruption). *)
