(** Handles of input images, and the reader of a Keeper's image directory.

    The handle is the SHA-256 of the raw bytes — a plain string that survives
    JSON and checkpoint round-trips. A checkpoint persists only the handle and
    the bytes are reloaded on demand. New images go to [Attachment_store];
    {!load} reads a file named by its handle under the image directory. *)

type handle = private string
(** Opaque content hash (SHA-256 hex). {!of_string} makes one from a stored
    digest. *)

val to_string : handle -> string
(** The on-disk / on-checkpoint string form of a handle. *)

val of_string : string -> handle
(** Wrap a handle string. No I/O; integrity is verified later by {!load} (a
    wrong string fails closed there). *)

type load_error =
  | Malformed_handle of string
  | Missing_artifact of string
  | Hash_mismatch of string
  | Read_failed of string

val load_error_to_string : load_error -> string

val load : dir:string -> handle -> (string, load_error) result
(** [load ~dir h] reads the bytes for [h]. Checks [dir] directly, falling back
    to [dir/frames] if present. [Error] (never a silent empty success)
    if: [h] is not a canonical 64-char lowercase-hex handle (rejected before any
    filesystem access, so a forged "../" handle cannot read outside [dir]); the
    file is absent; or the stored bytes do not hash back to [h] (corruption). *)
