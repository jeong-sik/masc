(** HTTP routes for shared Markdown artifact block drafts (RFC
    workspace-documents-are-written-together §4.2–§4.4):
    - [POST /api/v1/artifact-drafts] — open (or return existing) draft
    - [GET /api/v1/artifact-drafts/<id>?generation=&since=] — read full or delta
    - [POST /api/v1/artifact-drafts/<id>/saves] — atomic block save batch
    - [POST /api/v1/artifact-drafts/<id>/discussion] — anchored comment/proposal
      command with typed Keeper [@mention] fanout
    - [POST /api/v1/artifact-drafts/<id>/publications] — publish draft revision *)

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

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
