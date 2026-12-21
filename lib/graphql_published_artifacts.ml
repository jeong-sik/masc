module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Store = Published_artifact_store
module Share = Published_artifact_share
open Result.Syntax

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  }

type host_detail =
  | Shown
  | Withheld

let withheld_file = "withheld"
let withheld_message = "artifact store unavailable"

let host_detail_of_caller caller =
  if Keeper_access.is_admin_session caller then Shown else Withheld

let sanitize_store_error ~host_detail (error : Store.error) =
  match host_detail with
  | Shown -> Store.error_message error
  | Withheld -> (
      match error with
      | Store.Unavailable raw ->
          Log.Misc.warn "GraphQL published artifacts store unavailable: %s" raw;
          withheld_message
      | Store.Commit_uncertain { id = _; revision = _; message = raw } ->
          Log.Misc.warn "GraphQL published artifacts commit uncertain: %s" raw;
          withheld_message
      | Store.Invalid _ | Store.Missing | Store.Conflict _ ->
          Store.error_message error)

let sanitize_share_error ~host_detail (error : Store.share_error) =
  match host_detail with
  | Shown -> Store.share_error_message error
  | Withheld -> (
      match error with
      | Store.Share_unavailable raw ->
          Log.Misc.warn "GraphQL published artifact share unavailable: %s" raw;
          withheld_message
      | Store.Share_invalid _
      | Store.Share_missing
      | Store.Share_operation_reused
      | Store.Share_commit_uncertain _ ->
          Store.share_error_message error)

let sanitize_diagnostic ~host_detail (file, message) =
  match host_detail with
  | Shown -> (file, message)
  | Withheld -> (withheld_file, withheld_message)

(* ------------------------------------------------------------------------- *)
(* Internal carriers                                                         *)
(* ------------------------------------------------------------------------- *)

type summary_view =
  { sv_artifact_id : string
  ; sv_url : string
  ; sv_revision : Published_artifact.revision
  }

(* Where a revision's body preview comes from. The store's listing clears
   every preview to keep its rows small, so a revision taken from the listing
   reads its stored preview from the store when a query selects it. *)
type preview =
  | Preview_in_ref
      (** [body.preview] is the answer: the stored preview for a revision
          read from the artifact record, the listing's empty one for the
          old [PublishedArtifactSummary]. *)
  | Preview_on_demand of
      { base_path : string
      ; artifact_id : string
      ; host_detail : host_detail
      }

type revision_view =
  { rv_revision : Published_artifact.revision
  ; rv_preview : preview
  }

let revision_in_ref rv_revision = { rv_revision; rv_preview = Preview_in_ref }

(* One artifact as [PublishedArtifact] gives it on every path (RFC
   every-entity-is-a-node §3.2 row 2): the id and URL, which do not change,
   and the latest revision. A [revision:] argument does not change it. *)
type artifact_view =
  { av_artifact_id : string
  ; av_url : string
  ; av_latest_revision : revision_view
  }

type listing_view =
  { lv_artifacts : summary_view list
  ; lv_published_artifacts : artifact_view list
  ; lv_diagnostics : (string * string) list
  }

type listing_result =
  | Listing_ok of listing_view
  | Listing_unavailable of string

type document_view =
  { dv_artifact : summary_view
  ; dv_published_artifact : artifact_view
  ; dv_content : string
  ; dv_media_refs : string list
  ; dv_revisions : Published_artifact.revision list
  ; dv_shared : bool
  ; dv_share_version : int
  ; dv_workspace_matched : bool
  }

type document_result =
  | Doc_ok of document_view
  | Doc_not_found of string
  | Doc_invalid_request of string
  | Doc_workspace_mismatch of string
  | Doc_unavailable of string

let string_opt key fields =
  match List.assoc_opt key fields with
  | Some (`String s) -> Some s
  | Some
      ( `Null
      | `Bool _
      | `Int _
      | `Intlit _
      | `Float _
      | `Assoc _
      | `List _ )
  | None ->
      None

let summary_view_of_json = function
  | `Assoc fields -> (
      match (string_opt "id" fields, string_opt "url" fields) with
      | Some artifact_id, Some url ->
          let revision_fields =
            List.filter
              (fun (k, _) ->
                not (String.equal k "id" || String.equal k "url"))
              fields
          in
          let* sv_revision =
            Published_artifact.revision_of_json (`Assoc revision_fields)
          in
          Ok { sv_artifact_id = artifact_id; sv_url = url; sv_revision }
      | Some _, None | None, Some _ | None, None ->
          Error "published artifact listing entry missing id or url")
  | `Null
  | `Bool _
  | `Int _
  | `Intlit _
  | `Float _
  | `String _
  | `List _ ->
      Error "published artifact listing entry must be a JSON object"

let artifact_view_of_listed ~base_path ~host_detail (s : summary_view) =
  { av_artifact_id = s.sv_artifact_id
  ; av_url = s.sv_url
  ; av_latest_revision =
      { rv_revision = s.sv_revision
      ; rv_preview =
          Preview_on_demand
            { base_path; artifact_id = s.sv_artifact_id; host_detail }
      }
  }

let decode_listing_artifacts rows =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
        let* item = summary_view_of_json row in
        loop (item :: acc) rest
  in
  loop [] rows

let require_human_member (auth : authorized) =
  if Auth_gate.is_human_member auth.caller then Ok ()
  else
    Error
      (Gql_field_error.Forbidden
         "service and player credentials do not read member artifacts")

let read_published_artifacts ~(auth : authorized) =
  let* () = require_human_member auth in
  let host_detail = host_detail_of_caller auth.caller in
  let base_path = auth.config.base_path in
  Domain_pool_ref.submit_io_or_inline
    ~name:"Graphql_published_artifacts.list" (fun () ->
      match Store.list ~base_path with
      | Error err ->
          Ok (Listing_unavailable (sanitize_store_error ~host_detail err))
      | Ok listing -> (
          match decode_listing_artifacts listing.artifacts with
          | Error raw ->
              Ok
                (Listing_unavailable
                   (sanitize_store_error ~host_detail (Store.Unavailable raw)))
          | Ok lv_artifacts ->
              let lv_diagnostics =
                List.map (sanitize_diagnostic ~host_detail) listing.diagnostics
              in
              let lv_published_artifacts =
                List.map
                  (artifact_view_of_listed ~base_path ~host_detail)
                  lv_artifacts
              in
              Ok
                (Listing_ok
                   { lv_artifacts; lv_published_artifacts; lv_diagnostics })))

let check_workspace_precondition ~config ~expected_base_path ~expected_masc_root
    =
  match (expected_base_path, expected_masc_root) with
  | None, None -> Ok false
  | Some _, None | None, Some _ ->
      Error
        (Doc_invalid_request
           (Workspace.expected_workspace_error_message
              Workspace.Invalid_workspace_precondition))
  | Some base_path, Some masc_root -> (
      let args =
        `Assoc
          [ ( "expected_workspace"
            , `Assoc
                [ ("base_path", `String base_path)
                ; ("masc_root", `String masc_root)
                ] )
          ]
      in
      match Workspace.validate_expected_workspace ~config args with
      | Ok _ -> Ok true
      | Error Workspace.Invalid_workspace_precondition ->
          Error
            (Doc_invalid_request
               (Workspace.expected_workspace_error_message
                  Workspace.Invalid_workspace_precondition))
      | Error Workspace.Workspace_precondition_failed ->
          Error
            (Doc_workspace_mismatch
               (Workspace.expected_workspace_error_message
                  Workspace.Workspace_precondition_failed)))

let read_published_artifact ~(auth : authorized) ~artifact_id ~revision
    ~expected_base_path ~expected_masc_root =
  let* () = require_human_member auth in
  let host_detail = host_detail_of_caller auth.caller in
  let invalid_revision =
    match revision with
    | Some n when n <= 0 -> true
    | Some _ | None -> false
  in
  if invalid_revision then
    Ok (Doc_invalid_request "revision must be a positive integer")
  else
    let base_path = auth.config.base_path in
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_published_artifacts.read" (fun () ->
        match
          check_workspace_precondition ~config:auth.config ~expected_base_path
            ~expected_masc_root
        with
        | Error refusal -> Ok refusal
        | Ok dv_workspace_matched -> (
            match
              Store.read_with_share ~base_path ~id:artifact_id ~revision
                ~allow_private:true
            with
            | Ok `Private ->
                Ok
                  (Doc_unavailable
                     "Authentication required unless external sharing is \
                      enabled for this artifact.")
            | Ok (`Allowed (_, { Published_artifact.revisions = []; _ }, _, _))
              ->
                Ok
                  (Doc_unavailable
                     (Printf.sprintf "artifact %s has no revisions" artifact_id))
            | Ok
                (`Allowed
                   ( snapshot
                   , ({ Published_artifact.revisions = latest :: _; _ } as
                      artifact)
                   , selected
                   , content )) ->
                let dv_published_artifact =
                  { av_artifact_id = artifact.Published_artifact.id
                  ; av_url = Published_artifact.url artifact.Published_artifact.id
                  ; av_latest_revision = revision_in_ref latest
                  }
                in
                let dv_artifact =
                  { sv_artifact_id = artifact.Published_artifact.id
                  ; sv_url = Published_artifact.url artifact.Published_artifact.id
                  ; sv_revision = selected
                  }
                in
                let dv_media_refs =
                  Published_artifact.extract_media_refs
                    selected.Published_artifact.format content
                in
                Ok
                  (Doc_ok
                     { dv_artifact
                     ; dv_published_artifact
                     ; dv_content = content
                     ; dv_media_refs
                     ; dv_revisions = artifact.Published_artifact.revisions
                     ; dv_shared = snapshot.Share.shared
                     ; dv_share_version = snapshot.Share.version
                     ; dv_workspace_matched
                     })
            | Error (`Artifact Store.Missing)
            | Error (`Share Store.Share_missing) ->
                Ok (Doc_not_found artifact_id)
            | Error (`Artifact (Store.Invalid msg))
            | Error (`Share (Store.Share_invalid msg)) ->
                Ok (Doc_invalid_request msg)
            | Error
                (`Artifact
                   ((Store.Unavailable _ | Store.Conflict _
                   | Store.Commit_uncertain _) as err)) ->
                Ok (Doc_unavailable (sanitize_store_error ~host_detail err))
            | Error
                (`Share
                   ((Store.Share_unavailable _ | Store.Share_operation_reused
                   | Store.Share_commit_uncertain _) as err)) ->
                Ok (Doc_unavailable (sanitize_share_error ~host_detail err))))

(* ------------------------------------------------------------------------- *)
(* GraphQL schema builders (polymorphic in ['ctx])                           *)
(* ------------------------------------------------------------------------- *)

let make_fields ~authorize =
  let format_enum =
    Schema.enum "PublishedArtifactFormat"
      ~values:
        [ Schema.enum_value "MARKDOWN" ~value:Published_artifact.Markdown
        ; Schema.enum_value "HTML" ~value:Published_artifact.Html
        ]
  in
  let blob_typ =
    Schema.obj "PublishedArtifactBlob"
      ~fields:
        [ Schema.field "sha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.body.sha256)
        ; Schema.field "bytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.body.bytes)
        ; Schema.field "mime"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.body.mime)
        ; Schema.io_field "preview"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) ->
              match r.rv_preview with
              | Preview_in_ref -> Ok r.rv_revision.body.preview
              | Preview_on_demand { base_path; artifact_id; host_detail } ->
                  Domain_pool_ref.submit_io_or_inline
                    ~name:"Graphql_published_artifacts.preview" (fun () ->
                      match
                        Store.read ~base_path ~id:artifact_id
                          ~revision:(Some r.rv_revision.revision)
                      with
                      | Ok (_, stored, _) ->
                          Ok stored.Published_artifact.body.preview
                      | Error err ->
                          Error
                            (Gql_field_error.Failed
                               (sanitize_store_error ~host_detail err))))
        ]
  in
  let summary_typ =
    Schema.obj "PublishedArtifactSummary"
      ~fields:
        [ Schema.field "artifactId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_artifact_id)
        ; Schema.field "url"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_url)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.revision)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.title)
        ; Schema.field "summary"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.summary)
        ; Schema.field "format"
            ~typ:(Schema.non_null format_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.format)
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.author)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.created_at)
        ; Schema.field "body"
            ~typ:(Schema.non_null blob_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> revision_in_ref s.sv_revision)
        ; Schema.field "taskId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.task_id)
        ; Schema.field "goalId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : summary_view) -> s.sv_revision.goal_id)
        ]
  in
  let revision_typ =
    Schema.obj "PublishedArtifactRevision"
      ~fields:
        [ Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.revision)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.title)
        ; Schema.field "summary"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.summary)
        ; Schema.field "format"
            ~typ:(Schema.non_null format_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.format)
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.author)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.created_at)
        ; Schema.field "body"
            ~typ:(Schema.non_null blob_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r)
        ; Schema.field "taskId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.task_id)
        ; Schema.field "goalId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : revision_view) -> r.rv_revision.goal_id)
        ]
  in
  let artifact_typ =
    Schema.obj "PublishedArtifact"
      ~doc:
        "One published artifact: its id and URL, which do not change, and \
         its latest revision. Every path gives the same values."
      ~fields:
        [ Schema.field "artifactId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : artifact_view) -> a.av_artifact_id)
        ; Schema.field "url"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : artifact_view) -> a.av_url)
        ; Schema.field "latestRevision"
            ~typ:(Schema.non_null revision_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (a : artifact_view) -> a.av_latest_revision)
        ]
  in
  let diagnostic_typ =
    Schema.obj "PublishedArtifactDiagnostic"
      ~fields:
        [ Schema.field "file"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((file, _error) : string * string) -> file)
        ; Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_file, error) : string * string) -> error)
        ]
  in
  let listing_typ =
    Schema.obj "PublishedArtifactsListing"
      ~fields:
        [ Schema.field "artifacts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null summary_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : listing_view) -> l.lv_artifacts)
        ; Schema.field "diagnostics"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null diagnostic_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : listing_view) -> l.lv_diagnostics)
        ; Schema.field "publishedArtifacts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null artifact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : listing_view) -> l.lv_published_artifacts)
        ]
  in
  let listing_unavailable_typ =
    Schema.obj "PublishedArtifactsUnavailable"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let listing_result_union = Schema.union "PublishedArtifactsResult" in
  let listing_as_ok = Schema.add_type listing_result_union listing_typ in
  let listing_as_unavailable =
    Schema.add_type listing_result_union listing_unavailable_typ
  in
  let inject_listing = function
    | Listing_ok l -> listing_as_ok l
    | Listing_unavailable msg -> listing_as_unavailable msg
  in
  let document_typ =
    Schema.obj "PublishedArtifactDocument"
      ~fields:
        [ Schema.field "artifact"
            ~typ:(Schema.non_null summary_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) -> d.dv_artifact)
        ; Schema.field "content"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) -> d.dv_content)
        ; Schema.field "mediaRefs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) -> d.dv_media_refs)
        ; Schema.field "revisions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null revision_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) ->
              List.map revision_in_ref d.dv_revisions)
        ; Schema.field "shared"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) -> d.dv_shared)
        ; Schema.field "shareVersion"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) -> d.dv_share_version)
        ; Schema.field "workspaceMatched"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) -> d.dv_workspace_matched)
        ; Schema.field "publishedArtifact"
            ~doc:
              "The artifact this document belongs to, with its latest \
               revision. The revision argument does not change it."
            ~typ:(Schema.non_null artifact_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) -> d.dv_published_artifact)
        ; Schema.field "selectedRevision"
            ~doc:
              "The revision the revision argument chose, or the latest one \
               without it. content holds its bytes."
            ~typ:(Schema.non_null revision_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : document_view) ->
              revision_in_ref d.dv_artifact.sv_revision)
        ]
  in
  let not_found_typ =
    Schema.obj "PublishedArtifactNotFound"
      ~fields:
        [ Schema.field "artifactId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (artifact_id : string) -> artifact_id)
        ]
  in
  let invalid_request_typ =
    Schema.obj "PublishedArtifactInvalidRequest"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let workspace_mismatch_typ =
    Schema.obj "PublishedArtifactWorkspaceMismatch"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let doc_unavailable_typ =
    Schema.obj "PublishedArtifactUnavailable"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let doc_result_union = Schema.union "PublishedArtifactResult" in
  let doc_as_ok = Schema.add_type doc_result_union document_typ in
  let doc_as_not_found = Schema.add_type doc_result_union not_found_typ in
  let doc_as_invalid_request =
    Schema.add_type doc_result_union invalid_request_typ
  in
  let doc_as_workspace_mismatch =
    Schema.add_type doc_result_union workspace_mismatch_typ
  in
  let doc_as_unavailable = Schema.add_type doc_result_union doc_unavailable_typ in
  let inject_document = function
    | Doc_ok d -> doc_as_ok d
    | Doc_not_found id -> doc_as_not_found id
    | Doc_invalid_request msg -> doc_as_invalid_request msg
    | Doc_workspace_mismatch msg -> doc_as_workspace_mismatch msg
    | Doc_unavailable msg -> doc_as_unavailable msg
  in
  [ Schema.io_field "publishedArtifacts"
      ~typ:(Schema.non_null listing_result_union)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        match
          authorize info.ctx ~parent:"Query" ~field:"publishedArtifacts"
        with
        | Error msg -> Error msg
        | Ok auth -> Result.map inject_listing (read_published_artifacts ~auth))
  ; Schema.io_field "publishedArtifact"
      ~typ:(Schema.non_null doc_result_union)
      ~args:
        Arg.
          [ Arg.arg "artifactId" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "revision" ~typ:Arg.int
          ; Arg.arg "expectedBasePath" ~typ:Arg.string
          ; Arg.arg "expectedMascRoot" ~typ:Arg.string
          ]
      ~resolve:(fun info () artifact_id revision expected_base_path
          expected_masc_root ->
        match authorize info.ctx ~parent:"Query" ~field:"publishedArtifact" with
        | Error msg -> Error msg
        | Ok auth ->
            Result.map inject_document
              (read_published_artifact ~auth ~artifact_id ~revision
                 ~expected_base_path ~expected_masc_root))
  ]
