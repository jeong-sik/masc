(** Keeper-authored Discord Components V2 presentations. All input, including
    replay, must pass {!make}. Only the dedicated question path may produce
    callbacks. Link buttons and link menus are presentation controls.

    @see <https://docs.discord.com/developers/components/reference> Components *)

type t

val make :
  content:string -> mention_user_ids:string list -> attachment_ids:string list ->
  Yojson.Safe.t -> (t, string) result
(** [content] becomes the first Text Display. Mention and attachment IDs
    are supplied by the surface after its ordinary validation. A component
    refers to an approved file as [attachment://<attachment_id>]. Unplaced
    uploads are displayed at the end. The whole post must fit one message.
    Validation errors locate malformed fields in the authored layout,
    before the generated message prefix and file displays. *)

val authored : t -> Yojson.Safe.t list
(** The exact component argument for approval, excluding generated fields. *)

val text : t -> string
(** Visible document text for history, omitting controls and private URLs. *)

val attachment_ids : t -> string list
val mention_user_ids : t -> string list

val visible_uploads : t -> (string * 'a) list -> (string * 'a) list
(** Keep uploads appearing at least once outside spoilers, including
    implicit File displays. Preserve the approved order for history. *)

val fields :
  t -> uploads:(string * string * string) list -> ((string * Yojson.Safe.t) list, string) result
(** Associate each approved attachment, in order, with its ID, wire filename
    and MIME type. Check media placement and rewrite attachment references.
    The result has [flags] and [components], never [content] or [embeds]. *)
