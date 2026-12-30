(** Standalone reports. Pure wire validation and projections; storage lives in
    [Published_artifact_store]. Revision bodies remain content-addressed. *)
type format =
  | Markdown
  | Html  (** Its scripts never run. *)
  | Html_with_scripts
      (** Reads as [Html] until the reader starts its scripts in the frame of
          [Server_page_frame]. No other place runs them. *)
type update = Create | Revise of { id : string; expected_revision : int }
(** In a publication request, an omitted link is [Unspecified], JSON null is
    [Clear], and a valid string is [Set]. Stored revisions use [string option]. *)
type link_update = Unspecified | Clear | Set of string

val link_update_fields : string -> link_update -> (string * Yojson.Safe.t) list
(** [name] as {!request_of_json} reads it back; nothing for [Unspecified]. *)

type request = private
  { update : update
  ; title : string
  ; summary : string
  ; format : format
  ; content : string
  ; task_id : link_update
  ; goal_id : link_update
  }
type revision =
  { revision : int
  ; title : string
  ; summary : string
  ; format : format
  ; author : string
  ; created_at : string
  ; body : Tool_output.artifact_ref
  ; task_id : string option
  ; goal_id : string option
  }
type t = { id : string; revisions : revision list }

val valid_id : string -> bool

val fresh_id : unit -> string
(** A new id in the form {!valid_id} accepts. *)

val invalid_id_message : string
(** The refusal for an id {!valid_id} rejects. It names the form a valid id
    takes, so a caller that passed another kind of id or dropped the prefix
    can tell from the refusal alone. *)

val optional_text : string -> (string * Yojson.Safe.t) list -> (string option, string) result
(** The field of that name when it carries text. Omitted and null are [None];
    a blank string, invalid UTF-8 or another JSON kind is an error. *)

val link_update : string -> (string * Yojson.Safe.t) list -> (link_update, string) result
(** The field of that name as a {!link_update}, refusing what
    {!optional_text} refuses. *)

val format_name : format -> string
val media_type : format -> string
val extract_media_refs : format -> string -> Agent_core_sha256.t list
(** Pure deterministic extractor of workspace media digests
    ([/api/v1/media/<sha256>], and for {!Markdown}
    also [![[media:<sha256>]]] / [![[media:<sha256>|caption]]] outside code
    fences and inline code spans). Sorted and deduplicated. *)
val required : string -> (string * Yojson.Safe.t) list -> (string, string) result
(** The text of the field of that name. A field that is omitted, blank, not
    valid UTF-8 or another JSON kind is an error. *)

val update_of_fields : (string * Yojson.Safe.t) list -> (update, string) result
(** Whether the fields of a request publish a new document or a new version of
    the one they name. The rest of the request is not read. *)

val request_of_json : Yojson.Safe.t -> (request, string) result
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
val revision_to_json : revision -> Yojson.Safe.t
val revision_of_json : Yojson.Safe.t -> (revision, string) result
val summary_to_json : id:string -> revision -> Yojson.Safe.t
val list_summary_to_json : id:string -> revision -> Yojson.Safe.t
(** Listing projection of {!summary_to_json} with [body._blob.preview] cleared
    to [""], keeping [sha256], [bytes] and [mime] intact while avoiding
    multi-hundred-kilobyte preview repetition across artifact listings. *)
val publication_fields :
  ?media_refs:Agent_core_sha256.t list ->
  ?missing_media_refs:Agent_core_sha256.t list ->
  public_base:string option ->
  id:string ->
  revision ->
  (string * Yojson.Safe.t) list
(** The fields of {!publication_to_json}, for callers that also provide
    their own actions alongside a publication receipt. *)
val publication_to_json :
  ?media_refs:Agent_core_sha256.t list ->
  ?missing_media_refs:Agent_core_sha256.t list ->
  public_base:string option ->
  id:string ->
  revision ->
  Yojson.Safe.t
(** With [public_base], also {!public_link_fields} of the published revision. *)
val url : ?revision:int -> string -> string

val shared_view_prefix : string
(** The path a shared artifact is served under, without a login. *)

val public_url : public_base:string -> ?revision:int -> string -> string
(** [public_base] followed by {!url}: the dashboard page of the artifact on
    the address people open. That page asks for a login. *)

val share_url : public_base:string -> string -> string
(** [public_base] followed by {!shared_view_prefix} and the id: the page a
    reader without an account opens. It answers only while the artifact is
    shared. *)

val configured_share_url : shared:bool -> string -> string option
(** The reader link on the workspace's configured public address. Derive it
    from the current share and address, never from a previous operation or
    the address on which the server accepted a connection. *)

val public_link_fields :
  public_base:string option -> ?revision:int -> string -> (string * Yojson.Safe.t) list
(** [public_url] of the artifact's latest page, and with [revision] also
    [public_revision_url] of that revision, when the workspace has a public
    address. Empty when it has none: a link on the listener's own address
    opens only on the server's computer. *)

val share_fields :
  public_base:string option -> shared:bool -> string -> (string * Yojson.Safe.t) list
(** [shared], and [share_url] while the artifact is shared and the workspace
    has a public address. *)
