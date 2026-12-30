(** HTTP routes for shared Markdown artifact block drafts (RFC
    workspace-documents-are-written-together §4.2–§4.4 & §4.7):
    - [POST /api/v1/artifact-drafts] — open (or return existing) draft
    - [POST /api/v1/artifact-drafts/imports] — extract text from a document
      attachment into a new Markdown artifact and open its shared draft
    - [GET /api/v1/artifact-drafts/<id>?generation=&since=] — read full or delta
    - [POST /api/v1/artifact-drafts/<id>/saves] — atomic block save batch
    - [POST /api/v1/artifact-drafts/<id>/discussion] — anchored comment/proposal
      command with typed Keeper [@mention] fanout
    - [POST /api/v1/artifact-drafts/<id>/publications] — publish draft revision
    - [POST /api/v1/artifact-drafts/<id>/exports] — export draft snapshot to
      DOCX/PPTX/PDF/XLSX/HWPX/HWP and record durable attachment in draft ledger *)

type response =
  { status : Httpun.Status.t
  ; json : Yojson.Safe.t
  }

val open_draft :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  config:Workspace.config ->
  actor:string ->
  body:string ->
  unit ->
  response

val read :
  config:Workspace.config ->
  artifact_id:string ->
  generation:string option ->
  since:int option ->
  response

val save :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  config:Workspace.config ->
  actor:string ->
  artifact_id:string ->
  body:string ->
  unit ->
  response
(** On a committed save or exact replay, the response identifies the original
    [target], [expected] revision and [request] alongside the committed [rev].
    A failed or uncertain save never supplies a new request ID. *)

val discuss :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  config:Workspace.config ->
  actor:string ->
  artifact_id:string ->
  body:string ->
  unit ->
  response

val publish :
  config:Workspace.config ->
  actor:string ->
  artifact_id:string ->
  body:string ->
  response
(** [draft_revision] identifies the rendered snapshot, and [rev] is the
    possibly newer draft head. After [base_uncertain], repeat the request
    with [recover_publication] set to the returned publication number to
    finish only that publication's base update. *)

val export_draft :
  ?runner:Document_renderer.runner ->
  config:Workspace.config ->
  actor:string ->
  artifact_id:string ->
  body:string ->
  unit ->
  response
(** An optional [export_id] (canonical UUIDv7) correlates one render attempt
    with the committed result. It does not deduplicate repeated submissions.
    The returned [target] comes from the snapshot used to render the file. *)

val import_draft :
  ?runner:Document_renderer.runner ->
  ?pdf_extractor:(base_path:string -> bytes:string -> (string list, Verification_pdf_inspection.error) result) ->
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  config:Workspace.config ->
  actor:string ->
  body:string ->
  unit ->
  response
(** [import_id] optionally identifies one attempt (canonical UUIDv7).
    Both a successful import and a published document whose draft could
    not be opened name the source attachment and format. The latter
    preserves its refusal and adds [import_status = "published"]. An
    attempt ID does not make creating a new document idempotent. *)

val normalize_imported_markdown :
  is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  string ->
  (string, [ `Empty | `Invalid_utf8 | `Unrenderable of string ]) result
(** Normalize extracted document text into valid {!Draft_block_markdown}
    without dropping content: preserves valid headings/lists/tables directly,
    clamps [####+] headings to [H3], escapes raw HTML hazards, and falls back
    losslessly when extracted text contains unbalanced markup. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
