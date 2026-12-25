(** The harness bundles of group checks.

    Each bundle is one file in the operator's config folder, named by the
    SHA-256 of its bytes: [<config root>/check-harnesses/<sha256>.tar]. A
    group's check names its bundle by that digest ([harness_sha256]). The
    bundles live beside the group files that name them, so the blob sweep
    never sees them: it leaves the whole config folder alone. A bundle stays
    until the operator deletes its file. *)

val dirname : string
(** ["check-harnesses"], below the config root. *)

val path : config_root:string -> sha256:Agent_core_sha256.t -> string

type put_error =
  | Empty  (** No bytes. *)
  | Write_failed of string

val put_error_to_string : put_error -> string

val put : config_root:string -> string -> (Agent_core_sha256.t, put_error) result
(** Write the bytes under their digest and give the digest back. Writing
    bytes that are already there writes the same file again. *)

type read_error =
  | Unreadable of string
  | Digest_mismatch of { actual : Agent_core_sha256.t }
      (** The file's bytes are not the ones its name says. *)

val read_error_to_string : read_error -> string

val read
  :  config_root:string
  -> sha256:Agent_core_sha256.t
  -> (string option, read_error) result
(** The bundle named [sha256]; [Ok None] when there is no such file. *)
