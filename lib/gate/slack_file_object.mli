(** Slack's file object, as an event, [files.info] and a message's [files]
    carry it. *)

(** Whether the app may see a file's metadata. Slack documents [visible] and
    [check_file_info] but does not enumerate the field, so an unrecognised value
    is carried through rather than folded into either known case. *)
type access =
  | Visible
  | Check_file_info  (** Slack Connect: metadata needs a separate files.info call. *)
  | Unknown_access of string
  | Malformed_access

type creator =
  | User of { user_id : string; team_id : string option }
  | Bot of string
(** From Slack's [user], [user_team], [bot_id] and [bot_user_id].
    [source_team] is the origin of the file, not its creator's identity.
    https://docs.slack.dev/reference/objects/file-object/ *)

(** Slack guarantees only [id]: [name] may be null for unnamed files, and
    [permalink]/[url_private]/[url_private_download] need the files:read
    scope. Everything else is therefore optional rather than required. *)
type t =
  { if_id : string
  ; if_creator : creator option
  ; if_name : string option
  ; if_mimetype : string option
  ; if_size : int option  (** Bytes. *)
  ; if_permalink : string option
  ; if_access : access option
  ; if_url_private : string option
  ; if_url_private_download : string option
  ; if_preview_url : string option
      (** The largest thumbnail Slack made ([thumb_1024] down to
          [thumb_360]). Slack does not document its image format; whoever
          reads it judges the bytes. *)
  }

val access_permits_read : t -> bool
(** Use only on current [files.info] details, never to authorize an event URL.
    A malformed or unknown value leaves access unverified. *)

val display_json : ?fallback:t -> t -> Yojson.Safe.t
(** Only ID, name, type and size. The original listing for this same file
    can supply missing fields after a successful refresh. *)

val valid_id : string -> bool
(** An opaque file identifier, never a path, address or Slack markup. *)

type image_source = Public of string | Hosted_id of string | Hosted_url
val image_source : Yojson.Safe.t -> image_source option
(** Exactly one [image_url], [slack_file.id] or [slack_file.url]. The
    private URL is deliberately absent from the decoded source. *)

val decode : Yojson.Safe.t -> t option
(** [None] when the object has no unique, nonblank [id]. A file is described with whatever
    came, never dropped for a missing field. *)

val of_image : Yojson.Safe.t -> t option
(** A Slack image block or element naming a file by id. Neither an
    external image nor a URL from an authored block is an upload id. *)

val download_url : t -> string option
(** [if_url_private_download] when present, otherwise [if_url_private]. *)
