(** Approved filenames and file attributes for ordinary Slack and Discord
    uploads. Gate records contain no file contents. *)

type t
val field : string
val positional : t
(** Pre-existing approvals carry only attachment IDs. Resolve them with
    stable positional names, ignoring later changes to the store's names. *)

val discord_ids : Keeper_surface_post.discord_files -> Agent_core_sha256.t list
val slack_ids : Keeper_surface_post.slack_files -> Agent_core_sha256.t list
(** Explicit, untransformed uploads in wire order. A voice message sends
    transcoded audio, so no stored file names its upload. *)

val capture :
  base_path:string -> redact:(string -> string) -> Agent_core_sha256.t list -> (t, string) result
(** Read only metadata after checking file access. Freeze names after
    redaction and filename validation. *)

val fields : t -> (string * Yojson.Safe.t) list
val decode :
  ids:Agent_core_sha256.t list -> (string * Yojson.Safe.t) list -> (t, string) result
(** Validate the Gate record against the ordered list of approved IDs.
    Repeated keys, noncanonical MIME types and mismatched IDs are errors. *)

val filename : t -> index:int -> Attachment_store.meta -> (string, string) result
(** One-based upload position. Check the file ID, MIME type and size before
    use. A new name on a deduplicated blob never changes the wire name. *)

type upload = { filename : string; mime_type : string; bytes : string }

val load :
  t -> index:int -> Attachment_store.t -> sha256:Agent_core_sha256.t -> (upload, string) result
(** Read an ordinary upload for delivery. Check its metadata against the
    approval and its actual length against the stored byte count. *)
