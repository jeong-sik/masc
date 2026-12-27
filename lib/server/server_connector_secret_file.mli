(** A connector's credential file: only its owner can read it, in a folder only
    its owner can open. *)

(** Where a {!write} that failed had got to.
    - [Write_before_rename]: the file from before is still in place.
    - [Write_after_rename]: the new file is in place and only the sync of its
      folder failed. The caller goes on with the new file before it reports the
      error. *)
type write_error =
  | Write_before_rename of string
  | Write_after_rename of string

val write_error_to_string : write_error -> string

val write : path:string -> string -> (unit, write_error) result
(** Replace the file at [path] whole ([0o600]), making its folder ([0o700]) when
    it is absent. An error never quotes the content. *)

val sync_folder : string -> unit
(** Ask the disk to keep what was removed from this folder. A folder that cannot
    be synced is left as it is. *)
