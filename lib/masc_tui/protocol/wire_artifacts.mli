(** Published artifact wire codecs: list, detail, checks, and shares. *)

val published_artifacts_path : string
(** [GET /graphql] path of [Query.publishedArtifacts]. *)

val published_artifact_detail_path : id:string -> ?revision:int -> unit -> string
(** [GET /graphql] path of [Query.publishedArtifact]. *)

val published_artifact_checks_path : string
val published_artifact_checks_read_path : string
val published_artifact_shares_path : string

(** {1 Artifacts} *)

type artifact_format = [ `Html | `Markdown ]

(** What a revision was published as. A body's MIME type does not tell a page
    that carries scripts from one that does not. *)
type revision_format = [ artifact_format | `Html_with_scripts ]

(** The content-addressed body of an artifact's latest revision. *)
type artifact_body = {
  sha256 : string;
  bytes : int;
  mime : string;
}

(** One [Query.publishedArtifacts] row: the latest revision of a
    published artifact. [id] is the stable [artifact-<32hex>] key; [body]
    changes with every revision. *)
type artifact_entry = {
  id : string;
  revision : int;
  title : string;
  summary : string;
  author : string;
  created_at_unix : float;
  body : artifact_body;
}

val artifact_format_of_entry : artifact_entry -> artifact_format
(** Infer [`Html] vs [`Markdown] from [a.body.mime]. *)

type artifact_revision_summary = {
  revision : int;
  title : string;
  summary : string;
  format : revision_format;
  author : string;
  created_at_unix : float option;
  sha256 : string;
  bytes : int;
  mime_type : string;
  preview : string option;
  task_id : string option;
  goal_id : string option;
}

type reader_access =
  | Private
  | Shared_without_address
  | Shared_at of Masc_tui_core.External_url.t

type artifact_sharing = { access : reader_access; version : int }

val is_shared : artifact_sharing -> bool

type published_artifact_detail = {
  artifact : artifact_entry;
  content : string;
  revisions : artifact_revision_summary list;
  sharing : artifact_sharing option;
}

(** The text to write to a file. A page that carries scripts is refused: in a
    saved file they would run outside the dashboard's frame. *)
val content_to_save : published_artifact_detail -> (string, string) result

val artifact_extension : artifact_format -> string
type 'a artifact_read = Artifact_loaded of 'a | Artifact_store_unavailable of string

(** Keep a temporary store outage distinct from an invalid response so the
    next visit can retry the read. *)
val decode_artifacts_list_read :
  Yojson.Safe.t -> (artifact_entry list artifact_read, string) result
val decode_published_artifact_detail_read :
  Yojson.Safe.t -> (published_artifact_detail artifact_read, string) result

val decode_artifacts_list : Yojson.Safe.t -> (artifact_entry list, string) result
(** Decode a GraphQL [Query.publishedArtifacts] response via
    {!Planning_graphql_normalize} and {!Published_artifacts_graphql_j}. *)

val decode_published_artifact_detail :
  Yojson.Safe.t -> (published_artifact_detail, string) result
(** Decode a GraphQL [Query.publishedArtifact] response via
    {!Planning_graphql_normalize} and {!Published_artifact_graphql_j}. *)

type artifact_check = {
  id : string;
  revision : int;
  body_sha256 : string;
  checked : bool;
  change_id : string;
  changed_by : string;
  changed_at : string;
}

type artifact_check_listing = {
  checks : artifact_check list;
  unreadable : (string * string) list;
      (** The file and the reason of each record the server could not read.
          While there is one, a revision missing from [checks] may still have
          a record. *)
}

type artifact_share_result = {
  id : string;
  current : artifact_sharing;
  outcome : [ `Applied | `Conflict ];
}

val decode_artifact_checks : Yojson.Safe.t -> (artifact_check_listing, string) result
val decode_artifact_check_reply : Yojson.Safe.t -> (artifact_check, string) result

val encode_artifact_check_request :
  ?expected_workspace:(string * string) ->
  id:string ->
  revision:int ->
  body_sha256:string ->
  checked:bool ->
  expected_change_id:string option ->
  unit ->
  Yojson.Safe.t

val encode_artifact_share_request :
  expected_workspace:(string * string) ->
  id:string ->
  shared:bool ->
  operation_id:string ->
  expected_version:int ->
  expected_artifact_revision:int ->
  expected_artifact_sha256:string ->
  Yojson.Safe.t

val decode_artifact_share_response :
  expected_id:string -> Yojson.Safe.t -> (artifact_share_result, string) result
