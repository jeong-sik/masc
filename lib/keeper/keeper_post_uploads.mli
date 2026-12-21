(** Approved filenames and file attributes for ordinary Slack and Discord
    uploads. Content itself remains in the attachment store. *)

type t
val field : string
val positional : t
(** Pre-existing approvals carry only attachment IDs. Resolve them with
    stable positional names, ignoring later changes to the store's names. *)

val discord_ids : Keeper_surface_post.discord_files -> string list
val slack_ids : Keeper_surface_post.slack_files -> string list
(** Only ordinary uploads use the stored filename. A voice message and
    Discord component documents have their own wire names. *)

val capture :
  base_path:string -> redact:(string -> string) -> string list -> (t, string) result
(** Read only metadata after checking file access. Freeze names after
    redaction and filename validation. *)

val fields : t -> (string * Yojson.Safe.t) list
val decode :
  ids:string list -> (string * Yojson.Safe.t) list -> (t, string) result
(** Validate the Gate record against the ordered list of approved IDs.
    Repeated keys, incorrect types and mismatched IDs are errors. *)

val filename : t -> index:int -> Attachment_store.meta -> (string, string) result
(** One-based upload position. Check the file ID, MIME type and size before
    use. A new name on a deduplicated blob never changes the wire name. *)
