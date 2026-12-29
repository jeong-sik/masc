open Result.Syntax
open Json_decode_fields
open Wire_common

let published_artifacts_path = Published_artifacts_graphql_query.get_path

let published_artifact_detail_path ~id ?revision () =
  let revision =
    match revision with
    | Some r when r > 0 -> Some r
    | Some _ | None -> None
  in
  Published_artifact_graphql_query.get_path ~artifact_id:id ~revision

let published_artifact_checks_path = "/api/v1/published-artifact-checks"
let published_artifact_checks_read_path =
  Published_artifact_checks_graphql_query.get_path
let published_artifact_shares_path = "/api/v1/published-artifact-shares"

type artifact_format = [ `Html | `Markdown ]
type revision_format = [ artifact_format | `Html_with_scripts ]

type artifact_body = {
  sha256 : string;
  bytes : int;
  mime : string;
}

type artifact_entry = {
  id : string;
  revision : int;
  title : string;
  summary : string;
  author : string;
  created_at_unix : float;
  body : artifact_body;
}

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

let is_shared sharing =
  match sharing.access with
  | Private -> false
  | Shared_without_address | Shared_at _ -> true

let decode_sharing ~shared ~version url =
  let* access =
    match shared, url with
    | false, None -> Ok Private
    | false, Some _ -> Error "private artifact has a public link"
    | true, None -> Ok Shared_without_address
    | true, Some value ->
        (match Masc_tui_core.External_url.of_string value with
         | Some address -> Ok (Shared_at address)
         | None -> Error "invalid artifact share URL")
  in
  if version < 0 then Error "negative artifact share version"
  else Ok { access; version }

type published_artifact_detail = {
  artifact : artifact_entry;
  content : string;
  revisions : artifact_revision_summary list;
  sharing : artifact_sharing option;
}

let artifact_format_of_mime mime_type =
  let lower_mime = String.lowercase_ascii (String.trim mime_type) in
  if
    String.starts_with ~prefix:"text/html" lower_mime
    || String.starts_with ~prefix:"application/xhtml" lower_mime
  then `Html
  else `Markdown

let artifact_format_of_entry (a : artifact_entry) =
  artifact_format_of_mime a.body.mime

let artifact_extension = function
  | `Html -> ".html"
  | `Markdown -> ".md"

let gql_artifact_nonblank_opt raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then None else Some trimmed

let gql_artifact_require_nonblank ~field raw =
  match gql_artifact_nonblank_opt raw with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "field %S must not be blank" field)

let decode_gql_artifact_summary ~id ~revision ~title ~summary ~author
    ~created_at ~sha256 ~bytes ~mime =
  let* id = gql_artifact_require_nonblank ~field:"artifactId" id in
  let* () =
    if revision >= 1 then Ok ()
    else Error (Printf.sprintf "field \"revision\" must be >= 1, got %d" revision)
  in
  let* title = gql_artifact_require_nonblank ~field:"title" title in
  let* summary = gql_artifact_require_nonblank ~field:"summary" summary in
  let* author = gql_artifact_require_nonblank ~field:"author" author in
  let* created_at_unix = parse_rfc3339_unix created_at in
  let* sha256 = gql_artifact_require_nonblank ~field:"body.sha256" sha256 in
  let* () =
    if bytes >= 0 then Ok ()
    else Error (Printf.sprintf "field \"body.bytes\" must be >= 0, got %d" bytes)
  in
  let* mime = gql_artifact_require_nonblank ~field:"body.mime" mime in
  Ok
    ({ id; revision; title; summary; author; created_at_unix; body = { sha256; bytes; mime } }
      : artifact_entry)

let decode_gql_artifacts_list_item
    (row : Published_artifacts_graphql_t.published_artifact) =
  let latest = row.latest_revision in
  decode_gql_artifact_summary ~id:row.artifact_id ~revision:latest.revision
    ~title:latest.title ~summary:latest.summary ~author:latest.author
    ~created_at:latest.created_at ~sha256:latest.body.sha256
    ~bytes:latest.body.bytes ~mime:latest.body.mime

(* The document's artifact row: the artifact's id with the values of the
   revision the request selected. *)
let decode_gql_artifact_detail_summary
    (artifact : Published_artifact_graphql_t.published_artifact_ref)
    (selected : Published_artifact_graphql_t.published_artifact_selected_revision) =
  decode_gql_artifact_summary ~id:artifact.artifact_id
    ~revision:selected.sel_revision ~title:selected.sel_title
    ~summary:selected.sel_summary ~author:selected.sel_author
    ~created_at:selected.sel_created_at ~sha256:selected.sel_body.sel_sha256
    ~bytes:selected.sel_body.sel_bytes ~mime:selected.sel_body.sel_mime

let decode_gql_artifact_revision
    (row : Published_artifact_graphql_t.published_artifact_revision) =
  let* created_at_unix =
    match gql_artifact_nonblank_opt row.rev_created_at with
    | None -> Ok None
    | Some raw ->
        let* ts = parse_rfc3339_unix raw in
        Ok (Some ts)
  in
  let* sha256 =
    gql_artifact_require_nonblank ~field:"revisions[].body.sha256"
      row.rev_body.sha256
  in
  let* () =
    if row.rev_body.bytes >= 0 then Ok ()
    else
      Error
        (Printf.sprintf "field \"revisions[].body.bytes\" must be >= 0, got %d"
           row.rev_body.bytes)
  in
  let mime_type =
    Option.value (gql_artifact_nonblank_opt row.rev_body.mime)
      ~default:"text/plain"
  in
  let format =
    match row.rev_format with
    | Published_artifact_graphql_t.Format_html -> `Html
    | Published_artifact_graphql_t.Format_html_with_scripts -> `Html_with_scripts
    | Published_artifact_graphql_t.Format_markdown -> `Markdown
  in
  Ok
    {
      revision = row.rev_revision;
      title = Option.value (gql_artifact_nonblank_opt row.rev_title) ~default:"";
      summary = row.rev_summary;
      format;
      author =
        Option.value (gql_artifact_nonblank_opt row.rev_author) ~default:"";
      created_at_unix;
      sha256;
      bytes = row.rev_body.bytes;
      mime_type;
      preview = Some row.rev_body.preview;
      task_id = Option.bind row.task_id gql_artifact_nonblank_opt;
      goal_id = Option.bind row.goal_id gql_artifact_nonblank_opt;
    }

type 'a artifact_read = Artifact_loaded of 'a | Artifact_store_unavailable of string

let artifact_value = function
  | Artifact_loaded value -> Ok value
  | Artifact_store_unavailable message -> Error message

let decode_artifacts_list_read json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Published_artifacts_graphql_t.query_root) =
    try
      Ok
        (Published_artifacts_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("publishedArtifacts GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("publishedArtifacts GraphQL JSON error: " ^ msg)
  in
  match root.Published_artifacts_graphql_t.published_artifacts with
  | Published_artifacts_graphql_t.PublishedArtifactsListing listing ->
      let* rows =
        decode_list "publishedArtifacts.publishedArtifacts"
          decode_gql_artifacts_list_item listing.artifacts
      in
      Ok (Artifact_loaded rows)
  | Published_artifacts_graphql_t.PublishedArtifactsUnavailable unavail ->
      Ok (Artifact_store_unavailable ("publishedArtifacts unavailable: " ^ unavail.message))

let decode_artifacts_list json = Result.bind (decode_artifacts_list_read json) artifact_value

let content_to_save (detail : published_artifact_detail) =
  match
    List.find_opt
      (fun (revision : artifact_revision_summary) ->
        Int.equal revision.revision detail.artifact.revision)
      detail.revisions
  with
  | Some { format = `Html | `Markdown; _ } -> Ok detail.content
  | Some { format = `Html_with_scripts; _ } ->
      Error "this page carries scripts; download it from the dashboard, which turns them off"
  | None ->
      Error (Printf.sprintf "the server did not list revision %d of this artifact" detail.artifact.revision)

let decode_published_artifact_detail_read json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Published_artifact_graphql_t.query_root) =
    try
      Ok
        (Published_artifact_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("publishedArtifact GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("publishedArtifact GraphQL JSON error: " ^ msg)
  in
  match root.Published_artifact_graphql_t.published_artifact with
  | Published_artifact_graphql_t.PublishedArtifactDocument doc ->
      let* artifact = decode_gql_artifact_detail_summary doc.artifact doc.selected in
      let* revisions =
        decode_list "publishedArtifact.revisions" decode_gql_artifact_revision
          doc.revisions
      in
      let* sharing =
        decode_sharing ~shared:doc.shared ~version:doc.share_version doc.share_url
      in
      Ok (Artifact_loaded { artifact; content = doc.content; revisions; sharing = Some sharing })
  | Published_artifact_graphql_t.PublishedArtifactNotFound nf ->
      Error
        (Printf.sprintf "publishedArtifact %S not found" nf.missing_artifact_id)
  | Published_artifact_graphql_t.PublishedArtifactInvalidRequest inv ->
      Error ("publishedArtifact invalid request: " ^ inv.invalid_message)
  | Published_artifact_graphql_t.PublishedArtifactWorkspaceMismatch mm ->
      Error ("publishedArtifact workspace mismatch: " ^ mm.mismatch_message)
  | Published_artifact_graphql_t.PublishedArtifactUnavailable unavail ->
      Ok (Artifact_store_unavailable ("publishedArtifact unavailable: " ^ unavail.unavail_message))

let decode_published_artifact_detail json =
  Result.bind (decode_published_artifact_detail_read json) artifact_value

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
}

type artifact_share_result = {
  id : string;
  current : artifact_sharing;
  outcome : [ `Applied | `Conflict ];
}

let decode_artifact_check_entry json =
  let* id = required_nonblank_string json "id" in
  let* revision = required_int_field json "revision" in
  let* body_sha256 = required_nonblank_string json "body_sha256" in
  let* checked = required_bool_field json "checked" in
  let* change_id = required_nonblank_string json "change_id" in
  let* changed_by = required_nonblank_string json "changed_by" in
  let* changed_at = required_nonblank_string json "changed_at" in
  Ok { id; revision; body_sha256; checked; change_id; changed_by; changed_at }

let decode_artifact_check_row (row : Published_artifact_checks_graphql_t.artifact_check) :
    (artifact_check, string) result =
  let require_nonblank field value =
    if String.equal (String.trim value) "" then
      Error (Printf.sprintf "publishedArtifactChecks.checks[].%s must not be blank" field)
    else Ok value
  in
  let* id = require_nonblank "id" row.id in
  let* body_sha256 = require_nonblank "bodySha256" row.body_sha256 in
  let* change_id = require_nonblank "changeId" row.change_id in
  let* changed_by = require_nonblank "changedBy" row.changed_by in
  let* changed_at = require_nonblank "changedAt" row.changed_at in
  let checked =
    match row.state with
    | Published_artifact_checks_graphql_t.CHECKED -> true
    | Published_artifact_checks_graphql_t.UNCHECKED -> false
  in
  Ok { id; revision = row.revision; body_sha256; checked; change_id; changed_by; changed_at }

let decode_artifact_checks json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Published_artifact_checks_graphql_t.query_root) =
    try
      Ok
        (Published_artifact_checks_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("artifact checks GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("artifact checks GraphQL JSON error: " ^ msg)
  in
  match root.Published_artifact_checks_graphql_t.published_artifact_checks with
  | ArtifactChecksUnavailable u -> Error ("artifact checks unavailable: " ^ u.detail)
  | ArtifactChecksListing l ->
      List.fold_left
        (fun acc row ->
          let* xs = acc in
          let* decoded = decode_artifact_check_row row in
          Ok (decoded :: xs))
        (Ok []) l.checks
      |> Result.map (fun checks ->
             {
               checks = List.rev checks;
               unreadable =
                 List.map
                   (fun
                     (d :
                       Published_artifact_checks_graphql_t.artifact_check_diagnostic)
                   -> (d.file, d.error))
                   l.diagnostics;
             })

let decode_artifact_check_reply json =
  let* _, body = unwrap_v2_or_raw json in
  let* check_obj = required_object_field body "check" in
  decode_artifact_check_entry check_obj

let encode_artifact_check_request ?expected_workspace ~id ~revision ~body_sha256
    ~checked ~expected_change_id () =
  let ws_fields =
    match expected_workspace with
    | Some (base_path, masc_root) ->
        [
          ( "expected_workspace",
            `Assoc
              [ ("base_path", `String base_path); ("masc_root", `String masc_root) ] );
        ]
    | None -> []
  in
  let exp_change =
    match expected_change_id with
    | Some cid -> `String cid
    | None -> `Null
  in
  `Assoc
    (ws_fields
    @ [
        ("id", `String id);
        ("revision", `Int revision);
        ("body_sha256", `String body_sha256);
        ("checked", `Bool checked);
        ("expected_change_id", exp_change);
      ])

let encode_artifact_share_request ~expected_workspace:(base_path, masc_root) ~id
    ~shared ~operation_id ~expected_version ~expected_artifact_revision
    ~expected_artifact_sha256 =
  `Assoc
    [
      ( "expected_workspace",
        `Assoc
          [ ("base_path", `String base_path); ("masc_root", `String masc_root) ] );
      ("id", `String id);
      ("shared", `Bool shared);
      ("operation_id", `String operation_id);
      ("expected_version", `Int expected_version);
      ("expected_artifact_revision", `Int expected_artifact_revision);
      ("expected_artifact_sha256", `String expected_artifact_sha256);
    ]

let decode_artifact_share_response ~expected_id json =
  let* _, body = unwrap_v2_or_raw json in
  let* id = required_nonblank_string body "id" in
  let* () =
    if String.equal id expected_id then Ok ()
    else Error "artifact share response names a different document"
  in
  let* cur = required_object_field body "current" in
  let* shared = required_bool_field cur "shared" in
  let* version = required_nonnegative_int_field cur "version" in
  let* url = required_nullable_string_field body "current_share_url" in
  let* current = decode_sharing ~shared ~version url in
  let* receipt = required_object_field body "receipt" in
  let* outcome_str = required_nonblank_string receipt "outcome" in
  let* outcome =
    match outcome_str with
    | "applied" -> Ok `Applied
    | "conflict" -> Ok `Conflict
    | other -> Error ("unknown artifact share outcome: " ^ other)
  in
  Ok { id; current; outcome }
