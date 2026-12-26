(** Names seen on connector people and channels, kept across restarts.

    Live connector answers always win. Stored names are used only when the
    current event has no name. Connector and scope keep unrelated id spaces
    separate. *)

type scope =
  | Person
  | Slack_guest
  | Channel
  | Server
  | Role

val remember :
  base_dir:string ->
  connector:string ->
  scope:scope ->
  id:string ->
  name:string ->
  unit ->
  unit
(** Record a non-blank name for a non-blank id. Repeating the current name does
    not append another durable row. A new or changed name calls
    [Gate_connector_announce.changed ~connector_id:connector] after the row is
    written. *)

val remember_many :
  base_dir:string ->
  connector:string ->
  scope:scope ->
  (string * string) list ->
  unit
(** Record [(id, name)] pairs as {!remember} does, in one append. The
    connector is announced once when any row was written, so a directory page
    is one change. *)

val recall :
  base_dir:string -> connector:string -> scope:scope -> id:string -> string option
(** Recall the most recently observed name. Each scoped connector file is
    loaded once per process, so fallback cost does not grow per message. *)

val remember_slack_channels :
  base_dir:string -> team_id:string -> (string * string) list -> unit
(** Record observed channel names in the workspace of the receiving app. *)

val recall_slack_channel :
  base_dir:string -> team_id:string option -> channel_id:string -> string option
(** No workspace or only a historic bare channel ID gives no name. *)

val slack_person_name :
  base_dir:string -> team_id:string option -> user_id:string -> string option -> string option
(** Remember a live label or recall the last one for this person's own
    workspace and user id. A missing workspace allows only a live label,
    never reading or writing a name under a bare user id. *)

val entries :
  base_dir:string -> connector:string -> scope:scope -> (string * string) list
(** Current ID-to-name projection, sorted by ID. Name changes replace the
    projected value while the JSONL retains their append-only history. *)

val sanitize_display_name : string -> string option
(** Strip ANSI escape sequences, C0/DEL/C1 controls, Unicode line separators,
    and unsafe default-ignorable invisibles (bidi overrides, tag spoofing,
    lone joiners/selectors) while preserving printable ASCII, Hangul/CJK, and
    valid emoji sequences, then trim surrounding whitespace. Returns [None]
    when nothing displayable remains. *)

val path : base_dir:string -> connector:string -> scope:scope -> string
(** Durable JSONL path for this connector/scope mapping. *)

val dirname : string
(** The directory connector names sit in below [<base>/.masc]. *)

val default_page_limit : int
(** Rows in a page when the reader names no limit. *)

val max_page_limit : int
(** The most rows one page can hold. *)

type page =
  { total : int  (** Rows after the cursor, before the page is cut. *)
  ; mappings : (string * string) list  (** [(id, name)] of this page. *)
  ; next_after_id : string option  (** Last id of [mappings]. *)
  ; has_more : bool  (** Rows remain after this page. *)
  }

val page :
  (string * string) list -> after_id:string option -> limit:int -> page
(** [page entries ~after_id ~limit] cuts one page out of [entries], which are
    sorted by id: the first [limit] ids that sort after [after_id], or the
    first [limit] without a cursor. [limit] must be at least 1. *)
