open Server_utils
open Server_auth
open Result.Syntax

module Http = Http_server_eio
module Draft = Artifact_draft
module Store = Artifact_draft_store
module Discussion = Artifact_discussion

type response =
  { status : Httpun.Status.t
  ; json : Yojson.Safe.t
  }

let refusal_response refusal =
  let status, json = Server_refusal.to_status_and_json refusal in
  { status; json }

let refusal ?fields code message =
  refusal_response (Server_refusal.make ?fields code message)

let json_error ~status ~code ?(extra = []) message =
  { status
  ; json =
      `Assoc (("error", `String message) :: ("code", `String code) :: extra)
  }

let draft_unavailable =
  refusal Server_refusal.Code.(Draft Draft_unavailable)
    Draft.storage_unavailable_message

(* A journal this build cannot decode is not a storage outage: it keeps its
   own code so a reader can tell the two apart and an operator knows to remove
   the journal. The decode reason is logged by the store, never sent. *)
let store_unavailable_response : Store.store_unavailable -> response = function
  | Store.Journal_undecodable _ ->
    refusal Server_refusal.Code.(Draft Draft_journal_undecodable)
      Draft.journal_undecodable_message
  | Store.Fs_read _ | Store.Journal_admission _ | Store.Journal_tx _
  | Store.Attachment_read _ | Store.Store_io _ -> draft_unavailable

let ok json = { status = `OK; json }

let max_safe_int =
  if Int64.of_int max_int < 9_007_199_254_740_991L then max_int
  else Int64.to_int 9_007_199_254_740_991L

let exact_fields allowed json =
  Json_decode_fields.object_fields ~context:"draft request" ~required:[] ~optional:allowed json

let opt_nonblank key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) when String.trim s <> "" && String.is_valid_utf_8 s ->
    Ok (Some s)
  | Some _ -> Error (key ^ " must be a nonblank UTF-8 string")

let parse_import_link_update key fields =
  match List.assoc_opt key fields with
  | None -> Ok Published_artifact.Unspecified
  | Some `Null -> Ok Published_artifact.Clear
  | Some (`String s) when String.trim s <> "" && String.is_valid_utf_8 s ->
    Ok (Published_artifact.Set s)
  | Some _ -> Error (key ^ " must be null or a nonblank UTF-8 string")

let default_is_keeper ~config name =
  let raw = Keeper_id.Keeper_name.to_string name in
  if Keeper_registry.is_registered ~base_path:config.Workspace.base_path raw then
    true
  else
    match Keeper_status_detail.keeper_exists_config ~config raw with
    | Ok exists -> exists
    | Error _ -> Store.is_known_keeper ~base_path:config.Workspace.base_path name

let resolve_is_keeper ?is_keeper config =
  match is_keeper with
  | Some pred -> pred
  | None -> default_is_keeper ~config

let parse_json_with_workspace ~config ~body =
  let* json =
    Json_decode_fields.Typed.parse_json_string body
    |> Result.map_error (fun _syntax ->
      refusal Server_refusal.Code.Invalid_json "invalid JSON body")
  in
  match Workspace.validate_expected_workspace ~config json with
  | Ok cleaned -> Ok cleaned
  | Error err -> Error (refusal_response (Server_refusal.expected_workspace err))

let parse_link_update key fields json =
  match List.assoc_opt key fields with
  | None -> Ok Published_artifact.Unspecified
  | Some `Null -> Ok Published_artifact.Clear
  | Some
      (`String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    let* value =
      Json_decode_fields.Typed.optional_nonblank_utf8_field json key
    in
    (match value with
     | Some s -> Ok (Published_artifact.Set s)
     | None -> Ok Published_artifact.Clear)

let thread_view_to_json ~mention_statuses (tv : Store.thread_view) =
  Discussion.thread_to_json
    ~anchor_state:tv.anchor_state
    ~mention_statuses
    tv.thread

let full_view_json ~mention_statuses (view : Store.full_view) =
  `Assoc
    [ "mode", `String "full"
    ; "target", Draft.target_to_json view.draft.target
    ; "base_publication", `Int view.draft.base_publication
    ; "base_sha256", `String view.draft.base_sha256
    ; "rev", `Int view.draft.rev
    ; "blocks", `List (List.map Draft.block_to_json view.blocks)
    ; "content", `String view.content
    ; "threads", `List (List.map (thread_view_to_json ~mention_statuses) view.threads)
    ; "exports", `List (List.map Draft.export_record_to_json view.draft.exports)
    ; "next_request_id", `String (Random_id.uuid_v7 ())
    ]

let delta_view_json ~mention_statuses (view : Store.delta_view) =
  `Assoc
    [ "mode", `String "delta"
    ; "target", Draft.target_to_json view.target
    ; "base_publication", `Int view.base_publication
    ; "base_sha256", `String view.base_sha256
    ; "from_rev", `Int view.delta.from_rev
    ; "rev", `Int view.delta.rev
    ; "changed_blocks", `List (List.map Draft.block_to_json view.delta.changed_blocks)
    ; "deleted_blocks",
      `List
        (List.map
           (fun id -> `String (Draft_block.Block_id.to_string id))
           view.delta.deleted_blocks)
    ; "block_order",
      `List
        (List.map
           (fun id -> `String (Draft_block.Block_id.to_string id))
           view.delta.block_order)
    ; "threads", `List (List.map (thread_view_to_json ~mention_statuses) view.threads)
    ; "exports", `List (List.map Draft.export_record_to_json view.exports)
    ; "next_request_id", `String (Random_id.uuid_v7 ())
    ]

let artifact_error_response err =
  let json, status =
    Server_routes_http_routes_published_artifacts.public_error_response err
  in
  { status; json }

let open_error_response = function
  | Store.Open_invalid msg ->
    refusal Server_refusal.Code.(Draft Invalid_draft_open) msg
  | Store.Html_publication ->
    refusal Server_refusal.Code.(Draft Html_publication)
      (Store.open_error_message Store.Html_publication)
  | Store.Open_publication_moved { latest } as err ->
    refusal
      ~fields:[ "status", `String "publication_moved"; "latest", `Int latest ]
      Server_refusal.Code.(Draft Publication_moved)
      (Store.open_error_message err)
  | Store.Unsupported_markdown { line; structure } as err ->
    refusal
      ~fields:
        [ "line", `Int line
        ; "structure",
          `String (Draft_block_markdown.unsupported_structure_to_string structure)
        ]
      Server_refusal.Code.(Draft Unsupported_markdown)
      (Store.open_error_message err)
  | Store.Open_parse_error _ as err ->
    refusal Server_refusal.Code.(Draft Invalid_markdown_body)
      (Store.open_error_message err)
  | Store.Open_artifact_error err -> artifact_error_response err
  | Store.Open_unavailable err -> store_unavailable_response err
  | Store.Open_commit_uncertain ->
    refusal Server_refusal.Code.(Draft Draft_commit_uncertain)
      (Store.open_error_message Store.Open_commit_uncertain)

let read_error_response = function
  | Store.Read_invalid msg ->
    refusal Server_refusal.Code.(Draft Invalid_draft_read) msg
  | Store.Read_missing ->
    refusal Server_refusal.Code.(Draft Draft_not_found)
      (Store.read_error_message Store.Read_missing)
  | Store.Read_generation_changed target as err ->
    refusal
      ~fields:[ "target", Draft.target_to_json target ]
      Server_refusal.Code.(Draft Draft_generation_changed)
      (Store.read_error_message err)
  | Store.Read_unavailable err -> store_unavailable_response err

let discuss_error_response = function
  | Store.Discuss_invalid msg ->
    refusal Server_refusal.Code.(Draft Invalid_draft_discussion) msg
  | Store.Discuss_missing ->
    refusal Server_refusal.Code.(Draft Draft_not_found)
      (Store.discuss_error_message Store.Discuss_missing)
  | Store.Discuss_generation_changed target as err ->
    refusal
      ~fields:[ "target", Draft.target_to_json target ]
      Server_refusal.Code.(Draft Draft_generation_changed)
      (Store.discuss_error_message err)
  | Store.Discuss_conflict msg ->
    refusal Server_refusal.Code.(Draft Draft_discussion_conflict) msg
  | Store.Discuss_proposal_parse_error _ as err ->
    refusal Server_refusal.Code.(Draft Draft_discussion_conflict)
      (Store.discuss_error_message err)
  | Store.Discuss_anchor_unavailable state as err ->
    refusal
      ~fields:[ "anchor_state", Discussion.anchor_state_to_json state ]
      Server_refusal.Code.(Draft Draft_anchor_unavailable)
      (Store.discuss_error_message err)
  | Store.Discuss_unavailable err -> store_unavailable_response err
  | Store.Discuss_commit_uncertain ->
    refusal Server_refusal.Code.(Draft Draft_commit_uncertain)
      (Store.discuss_error_message Store.Discuss_commit_uncertain)

let open_draft ?is_keeper ~config ~actor ~body () =
  match parse_json_with_workspace ~config ~body with
  | Error resp -> resp
  | Ok json ->
    let parsed =
      let* _fields =
        Json_decode_fields.Typed.object_fields
          ~context:"draft open request"
          ~required:[]
          ~optional:[ "artifact_id"; "revision" ]
          json
      in
      let* artifact_id =
        let* id = Json_decode_fields.Typed.required_string_field json "artifact_id" in
        if Published_artifact.valid_id id then Ok id
        else
          Error
            (Json_decode_fields.Invalid_field_value
               { field = "artifact_id"
               ; reason = "must be a valid published artifact id"
               })
      in
      let* revision =
        Json_decode_fields.Typed.required_int_range_field
          json "revision" ~min:1 ~max:max_safe_int
      in
      Ok (artifact_id, revision)
    in
    (match parsed with
     | Error err ->
       refusal_response
         (Server_refusal.of_decode_error
            ~code:Server_refusal.Code.(Draft Invalid_draft_open)
            err)
     | Ok (artifact_id, revision) ->
       let is_keeper = resolve_is_keeper ?is_keeper config in
       match
         Systhread_host.run ~label:__FUNCTION__ (fun () ->
           Store.open_draft ~is_keeper ~base_path:config.Workspace.base_path
             ~actor ~artifact_id ~revision ())
       with
       | Error err -> open_error_response err
       | Ok view ->
         let mention_statuses =
           Store.lookup_mention_statuses ~config ~artifact_id
             ~threads:view.threads
         in
         ok (full_view_json ~mention_statuses view))

let read ~config ~artifact_id ~generation ~since =
  if not (Published_artifact.valid_id artifact_id) then
    refusal Server_refusal.Code.(Draft Invalid_draft_read) Published_artifact.invalid_id_message
  else
    match
      Systhread_host.run ~label:__FUNCTION__ (fun () ->
        Store.read ?since_generation:generation ?since
          ~base_path:config.Workspace.base_path ~artifact_id ())
    with
    | Error err -> read_error_response err
    | Ok (Store.Full view) ->
      let mention_statuses =
        Store.lookup_mention_statuses ~config ~artifact_id
          ~threads:view.threads
      in
      ok (full_view_json ~mention_statuses view)
    | Ok (Store.Delta view) ->
      let mention_statuses =
        Store.lookup_mention_statuses ~config ~artifact_id
          ~threads:view.threads
      in
      ok (delta_view_json ~mention_statuses view)

let save ?is_keeper ~config ~actor ~artifact_id ~body () =
  if not (Published_artifact.valid_id artifact_id) then
    refusal Server_refusal.Code.(Draft Invalid_draft_save) Published_artifact.invalid_id_message
  else
    match parse_json_with_workspace ~config ~body with
    | Error resp -> resp
    | Ok json ->
      let is_keeper = resolve_is_keeper ?is_keeper config in
      match Draft.save_of_author_json ~is_keeper json with
      | Error msg ->
        refusal Server_refusal.Code.(Draft Invalid_draft_save) msg
      | Ok save_req ->
        if not (String.equal save_req.target.artifact_id artifact_id) then
          refusal Server_refusal.Code.(Draft Invalid_draft_save)
            "target.artifact_id must match request path"
        else
          let res =
            Systhread_host.run ~label:__FUNCTION__ (fun () ->
              Store.save ~actor_is_keeper:false
                ~base_path:config.Workspace.base_path ~actor save_req)
          in
          let json = Draft.save_result_to_json res in
          (match res with
           | Draft.Saved _ ->
             let payload =
               match json with
               | `Assoc fields ->
                 `Assoc
                   (("next_request_id", `String (Random_id.uuid_v7 ())) :: fields)
               | other -> other
             in
             ok payload
           | Draft.Conflict _ | Draft.Generation_changed _ ->
             { status = `Conflict; json }
           | Draft.Invalid _ -> { status = `Bad_request; json }
           | Draft.Unavailable _ | Draft.Commit_uncertain ->
             { status = `Service_unavailable; json })

let discuss ?is_keeper ~config ~actor ~artifact_id ~body () =
  if not (Published_artifact.valid_id artifact_id) then
    refusal Server_refusal.Code.(Draft Invalid_draft_discussion)
      Published_artifact.invalid_id_message
  else
    match parse_json_with_workspace ~config ~body with
    | Error resp -> resp
    | Ok json ->
      let is_keeper = resolve_is_keeper ?is_keeper config in
      let parsed =
        let* _fields =
          Json_decode_fields.Typed.object_fields
            ~context:"draft discussion request"
            ~required:[]
            ~optional:[ "target"; "request" ]
            json
        in
        let* target_json =
          Json_decode_fields.Typed.required_member json "target"
        in
        let* target =
          Draft.target_of_json target_json
          |> Result.map_error (fun reason ->
            Json_decode_fields.Invalid_field_value { field = "target"; reason })
        in
        let* () =
          if String.equal target.artifact_id artifact_id then Ok ()
          else
            Error
              (Json_decode_fields.Invalid_field_value
                 { field = "target"
                 ; reason = "artifact_id must match request path"
                 })
        in
        let* req_json =
          Json_decode_fields.Typed.required_member json "request"
        in
        let* request =
          Discussion.request_of_author_json ~is_keeper req_json
          |> Result.map_error (fun reason ->
            Json_decode_fields.Invalid_field_value { field = "request"; reason })
        in
        Ok (target, request)
      in
      (match parsed with
       | Error err ->
         refusal_response
           (Server_refusal.of_decode_error
              ~code:Server_refusal.Code.(Draft Invalid_draft_discussion)
              err)
       | Ok (target, request) ->
         match
           Systhread_host.run ~label:__FUNCTION__ (fun () ->
             Store.discuss ~is_keeper ~actor_is_keeper:false
               ~base_path:config.Workspace.base_path ~actor ~target request)
         with
         | Error err -> discuss_error_response err
         | Ok { view; event; replayed } ->
           (* Mention broadcast and status lookup use Workspace_broadcast / Backend
              which run on the Eio request fiber, never inside Systhread_host.run. *)
           let deliveries =
             Store.dispatch_discussion_mentions ~config ~artifact_id
               ~threads:view.threads ~event
           in
           let immediate_statuses =
             List.map
               (fun ((m : Discussion.mention_receipt), status) ->
                  m.request_id, Store.mention_delivery_status_to_json status)
               deliveries
           in
           let stored_statuses =
             Store.lookup_mention_statuses ~config ~artifact_id
               ~threads:view.threads
             |> List.filter (fun (req_id, _) ->
               not (List.mem_assoc req_id immediate_statuses))
           in
           let mention_statuses = immediate_statuses @ stored_statuses in
           let delivery_json =
             List.map
               (fun ((m : Discussion.mention_receipt), status) ->
                  `Assoc
                    [ "keeper", `String (Keeper_id.Keeper_name.to_string m.keeper)
                    ; "request_id", `String m.request_id
                    ; "delivery", Store.mention_delivery_status_to_json status
                    ])
               deliveries
           in
           let payload =
             match full_view_json ~mention_statuses view with
             | `Assoc fields ->
               `Assoc
                 (("event", Discussion.event_to_json event)
                  :: ("replayed", `Bool replayed)
                  :: ("mention_deliveries", `List delivery_json)
                  :: fields)
             | other -> other
           in
           ok payload)

let publish ~config ~actor ~artifact_id ~body =
  if not (Published_artifact.valid_id artifact_id) then
    refusal Server_refusal.Code.(Draft Invalid_draft_publish)
      Published_artifact.invalid_id_message
  else
    match parse_json_with_workspace ~config ~body with
    | Error resp -> resp
    | Ok json ->
      let parsed =
        let* fields =
          Json_decode_fields.Typed.object_fields
            ~context:"draft publish request"
            ~required:[]
            ~optional:
              [ "target"
              ; "draft_revision"
              ; "title"
              ; "summary"
              ; "task_id"
              ; "goal_id"
              ]
            json
        in
        let* target_json =
          Json_decode_fields.Typed.required_member json "target"
        in
        let* target =
          Draft.target_of_json target_json
          |> Result.map_error (fun reason ->
            Json_decode_fields.Invalid_field_value { field = "target"; reason })
        in
        let* () =
          if String.equal target.artifact_id artifact_id then Ok ()
          else
            Error
              (Json_decode_fields.Invalid_field_value
                 { field = "target"
                 ; reason = "artifact_id must match request path"
                 })
        in
        let* draft_revision =
          Json_decode_fields.Typed.required_int_range_field
            json "draft_revision" ~min:0 ~max:max_safe_int
        in
        let* title =
          Json_decode_fields.Typed.optional_nonblank_utf8_field json "title"
        in
        let* summary =
          Json_decode_fields.Typed.optional_nonblank_utf8_field json "summary"
        in
        let* task_id = parse_link_update "task_id" fields json in
        let* goal_id = parse_link_update "goal_id" fields json in
        Ok (target, draft_revision, title, summary, task_id, goal_id)
      in
      (match parsed with
       | Error err ->
         refusal_response
           (Server_refusal.of_decode_error
              ~code:Server_refusal.Code.(Draft Invalid_draft_publish)
              err)
       | Ok (target, draft_revision, title, summary, task_id, goal_id) ->
         match
           Systhread_host.run ~label:__FUNCTION__ (fun () ->
             Store.publish ~base_path:config.Workspace.base_path ~actor ~target
               ~draft_revision ?title ?summary ~task_id ~goal_id ())
         with
         | Store.Published { publication; draft; already_current } ->
           let status = if already_current then `OK else `Created in
           { status
           ; json =
               `Assoc
                 [ "status", `String "published"
                 ; "already_current", `Bool already_current
                 ; "artifact",
                   Published_artifact.summary_to_json
                     ~id:draft.target.artifact_id publication
                 ; "target", Draft.target_to_json draft.target
                 ; "base_publication", `Int draft.base_publication
                 ; "base_sha256", `String draft.base_sha256
                 ; "rev", `Int draft.rev
                 ; "next_request_id", `String (Random_id.uuid_v7 ())
                 ]
           }
         | Store.Publication_moved { latest } ->
           refusal
             ~fields:
               [ "status", `String "publication_moved"; "latest", `Int latest ]
             Server_refusal.Code.(Draft Publication_moved)
             (Printf.sprintf
                "artifact was published externally (latest revision %d)" latest)
         | Store.Base_uncertain { publication } ->
           refusal
             ~fields:
               [ "status", `String "base_uncertain"
               ; "publication", `Int publication
               ]
             Server_refusal.Code.(Draft Base_uncertain)
             (Printf.sprintf
                "publication revision %d succeeded, but draft base update did not complete; retry the identical publish request"
                publication)
         | Store.Publish_invalid msg ->
           refusal Server_refusal.Code.(Draft Invalid_draft_publish) msg
         | Store.Publish_missing ->
           refusal Server_refusal.Code.(Draft Draft_not_found)
             "shared draft not found"
         | Store.Publish_generation_changed current_target ->
           refusal
             ~fields:
               [ "status", `String "generation_changed"
               ; "target", Draft.target_to_json current_target
               ]
             Server_refusal.Code.(Draft Draft_generation_changed)
             "shared draft generation changed; reopen the document"
         | Store.Publish_artifact_error err -> artifact_error_response err
         | Store.Publish_unavailable err -> store_unavailable_response err)

let transfer_storage_unavailable =
  json_error ~status:`Service_unavailable ~code:"draft_unavailable"
    "Shared draft storage is unavailable."

let transfer_store_unavailable : Store.store_unavailable -> response = function
  | Store.Journal_undecodable _ ->
    json_error ~status:`Service_unavailable
      ~code:
        (Server_refusal.Code.to_string
           Server_refusal.Code.(Draft Draft_journal_undecodable))
      Draft.journal_undecodable_message
  | Store.Fs_read _ | Store.Journal_admission _ | Store.Journal_tx _
  | Store.Attachment_read _ | Store.Store_io _ -> transfer_storage_unavailable

let transfer_artifact_error_response error =
  let json, status =
    Server_routes_http_routes_published_artifacts.public_error_response error
  in
  { status; json }

let transfer_open_error_response = function
  | Store.Open_unavailable err -> transfer_store_unavailable err
  | Store.Open_artifact_error error -> transfer_artifact_error_response error
  | ( Store.Open_invalid _ | Store.Html_publication | Store.Open_publication_moved _
    | Store.Unsupported_markdown _ | Store.Open_parse_error _
    | Store.Open_commit_uncertain ) as error -> open_error_response error

let renderer_refusal_response refusal =
  let public, message =
    match refusal with
    | Document_renderer.Corrupt _ ->
      let message = "document conversion failed" in
      Document_renderer.Corrupt { evidence = message }, message
    | Document_renderer.Empty_document ->
      refusal, "document produced no exportable content"
    | Document_renderer.Output_too_large { bytes } ->
      refusal, Printf.sprintf "document renderer output exceeded limit (%d bytes)" bytes
  in
  json_error ~status:(`Code 422) ~code:"document_refused"
    ~extra:[ "refusal", Document_renderer.refusal_to_json public ] message

let renderer_unavailable_response unavailable =
  let open Document_renderer in
  let public, message =
    match unavailable with
    | Image_missing ->
      unavailable, "document renderer image is not installed; run `masc document-renderer-setup`"
    | Engine_unreachable (Lane_addon_lifecycle.Unreachable _) ->
      let message = "container engine unreachable" in
      Engine_unreachable (Lane_addon_lifecycle.Unreachable message), message
    | Engine_unreachable (Lane_addon_lifecycle.Identity_unreadable _) ->
      let message = "container engine identity unreadable" in
      Engine_unreachable (Lane_addon_lifecycle.Identity_unreadable message), message
    | Spawn_failed _ ->
      let message = "document renderer could not start" in
      Spawn_failed message, message
    | Timed_out -> unavailable, "document renderer timed out while processing document"
    | Output_invalid _ ->
      let message = "document renderer produced invalid output" in
      Output_invalid message, message
    | Cancelled -> unavailable, "document renderer request was cancelled"
  in
  let code, recovery =
    match public with
    | Image_missing -> "image_missing", [ "setup_command", `String "masc document-renderer-setup" ]
    | Engine_unreachable _ | Spawn_failed _ | Timed_out | Output_invalid _ | Cancelled ->
      "renderer_unavailable", []
  in
  json_error ~status:`Service_unavailable ~code
    ~extra:(("unavailable", unavailable_to_json public) :: recovery) message

let export_draft ?runner ~config ~actor ~artifact_id ~body () =
  if not (Published_artifact.valid_id artifact_id) then
    json_error ~status:`Bad_request ~code:"invalid_draft_export"
      Published_artifact.invalid_id_message
  else
    match parse_json_with_workspace ~config ~body with
    | Error resp -> resp
    | Ok json ->
      let parsed =
        let* fields =
          exact_fields [ "format"; "target"; "draft_revision" ] json
        in
        let* format =
          match List.assoc_opt "format" fields with
          | Some (`String raw) ->
            (match Export_format.of_string raw with
             | Some f -> Ok f
             | None ->
               Error
                 "format must be one of docx, pptx, pdf, xlsx, hwpx")
          | Some _ | None ->
            Error "format is required (docx, pptx, pdf, xlsx, or hwpx)"
        in
        let* expected_generation =
          match List.assoc_opt "target" fields with
          | None | Some `Null -> Ok None
          | Some j ->
            let* target = Draft.target_of_json j in
            if String.equal target.artifact_id artifact_id then
              Ok (Some target.generation)
            else Error "target.artifact_id must match request path"
        in
        let* draft_revision =
          match List.assoc_opt "draft_revision" fields with
          | None | Some `Null -> Ok None
          | Some (`Int n)
            when n >= 0 && Int64.of_int n <= 9_007_199_254_740_991L ->
            Ok (Some n)
          | Some _ -> Error "draft_revision must be a non-negative integer"
        in
        Ok (format, expected_generation, draft_revision)
      in
      (match parsed with
       | Error msg ->
         json_error ~status:`Bad_request ~code:"invalid_draft_export" msg
       | Ok (format, expected_generation, draft_revision) ->
         (* Runs directly on the Eio request fiber because Document_renderer
            uses Eio synchronization and Process_eio subprocess execution. *)
         match
           Store.export_draft ?runner ?expected_generation ?draft_revision
             ~base_path:config.Workspace.base_path ~actor ~artifact_id ~format ()
         with
         | Store.Exported { format; draft_revision; attachment; record; exports } ->
           { status = `Created
           ; json =
               `Assoc
                 [ "status", `String "exported"
                 ; "format", `String (Export_format.to_string format)
                 ; "draft_revision", `Int draft_revision
                 ; "attachment", Attachment_store.meta_to_wire_json attachment
                 ; "export", Draft.export_record_to_json record
                 ; "exports", `List (List.map Draft.export_record_to_json exports)
                 ]
           }
         | Store.No_table ->
           json_error ~status:(`Code 422) ~code:"no_table"
             "draft contains no tables to export as xlsx"
         | Store.Unsupported_hwpx_export { reason } ->
           json_error ~status:(`Code 422) ~code:"unsupported_hwpx_export" reason
         | Store.Export_invalid msg ->
           json_error ~status:`Bad_request ~code:"invalid_draft_export" msg
         | Store.Export_missing ->
           json_error ~status:`Not_found ~code:"draft_not_found"
             "shared draft not found"
         | Store.Export_generation_changed current_target ->
           json_error ~status:`Conflict ~code:"draft_generation_changed"
             ~extra:
               [ "status", `String "generation_changed"
               ; "target", Draft.target_to_json current_target
               ]
             "shared draft generation changed; reopen the document"
         | Store.Export_refused refusal -> renderer_refusal_response refusal
         | Store.Export_unavailable unavailable ->
           renderer_unavailable_response unavailable
         | Store.Export_store_unavailable _ -> transfer_storage_unavailable)

(* --- Document import normalization & route ------------------------------- *)

let strip_utf8_bom s =
  if String.starts_with ~prefix:"\xef\xbb\xbf" s then
    String.sub s 3 (String.length s - 3)
  else s

let normalize_newlines s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i =
    if i >= len then Buffer.contents buf
    else
      match s.[i] with
      | '\r' ->
        Buffer.add_char buf '\n';
        if i + 1 < len && s.[i + 1] = '\n' then loop (i + 2) else loop (i + 1)
      | c ->
        Buffer.add_char buf c;
        loop (i + 1)
  in
  loop 0

let split_blank_line_chunks text =
  let lines = String.split_on_char '\n' text in
  let flush cur acc =
    match cur with
    | [] -> acc
    | rev_lines -> List.rev rev_lines :: acc
  in
  let rec loop cur acc = function
    | [] -> List.rev (flush cur acc)
    | line :: rest ->
      if String.trim line = "" then loop [] (flush cur acc) rest
      else loop (line :: cur) acc rest
  in
  loop [] [] lines

let escape_html_hazards s =
  let len = String.length s in
  let buf = Buffer.create len in
  for i = 0 to len - 1 do
    match s.[i] with
    | '<' -> Buffer.add_string buf "\\<"
    | '>' -> Buffer.add_string buf "\\>"
    | c -> Buffer.add_char buf c
  done;
  Buffer.contents buf

let escape_all_markdown_syntax s =
  let len = String.length s in
  let buf = Buffer.create (len + 16) in
  for i = 0 to len - 1 do
    match s.[i] with
    | ('\\' | '`' | '*' | '_' | '[' | ']' | '<' | '>' | '&' | '$' | '|'
      | '~' | '!' | '#' | '-' | '+' | '=' | ':' | '.' | ')') as c ->
      Buffer.add_char buf '\\';
      Buffer.add_char buf c
    | '\n' | '\r' -> Buffer.add_char buf ' '
    | c -> Buffer.add_char buf c
  done;
  Buffer.contents buf

let parse_atx_heading line =
  let trimmed = String.trim line in
  let len = String.length trimmed in
  let rec count_hashes i =
    if i < len && trimmed.[i] = '#' then count_hashes (i + 1) else i
  in
  let n = count_hashes 0 in
  if n >= 1 && n <= 6 && n < len && (trimmed.[n] = ' ' || trimmed.[n] = '\t') then
    let text = String.trim (String.sub trimmed n (len - n)) in
    if text = "" then None
    else
      let level =
        if n = 1 then Draft_block.H1
        else if n = 2 then Draft_block.H2
        else Draft_block.H3
      in
      Some (level, text)
  else None

let split_pipe_row line =
  let trimmed = String.trim line in
  let len = String.length trimmed in
  if len < 2 || trimmed.[0] <> '|' then None
  else
    let inner_start = 1 in
    let inner_end = if trimmed.[len - 1] = '|' then len - 1 else len in
    if inner_end <= inner_start then None
    else
      let body = String.sub trimmed inner_start (inner_end - inner_start) in
      let cells = String.split_on_char '|' body |> List.map String.trim in
      if cells = [] then None else Some cells

let is_separator_cell cell =
  let s = String.trim cell in
  let len = String.length s in
  len >= 3
  && String.for_all (fun c -> c = '-' || c = ':') s
  && String.contains s '-'

let parse_table_chunk ~escape_cell lines =
  match lines with
  | header_line :: sep_line :: row_lines ->
    (match split_pipe_row header_line, split_pipe_row sep_line with
     | Some header_cells, Some sep_cells
       when List.length header_cells = List.length sep_cells
            && List.for_all is_separator_cell sep_cells ->
       let cols = List.length header_cells in
       let rec parse_rows acc = function
         | [] -> Some (List.rev acc)
         | r :: rest ->
           (match split_pipe_row r with
            | Some cells when List.length cells = cols ->
              parse_rows (cells :: acc) rest
            | Some _ | None -> None)
       in
       (match parse_rows [] row_lines with
        | None -> None
        | Some body_rows ->
          let to_inline cell = [ Draft_block.Text (escape_cell cell) ] in
          let header = List.map to_inline header_cells in
          let rows = List.map (List.map to_inline) body_rows in
          (match Draft_block.table ~header ~rows with
           | Ok body -> Some { Draft_block_markdown.body; children = [] }
           | Error _ -> None))
     | Some _, Some _ | Some _, None | None, Some _ | None, None -> None)
  | [] | [ _ ] -> None

let sanitize_paragraph_line ~strict line =
  let trimmed = String.trim line in
  if strict then escape_all_markdown_syntax trimmed
  else
    let safe = escape_html_hazards trimmed in
    let safe =
      if String.starts_with ~prefix:":::" safe then "\\" ^ safe
      else if String.starts_with ~prefix:"[" safe then "\\" ^ safe
      else if String.starts_with ~prefix:"#" safe then "\\" ^ safe
      else if String.starts_with ~prefix:"---" safe
              || String.starts_with ~prefix:"***" safe
              || String.starts_with ~prefix:"___" safe
      then "\\" ^ safe
      else safe
    in
    safe

let render_chunks_as_markdown ~strict chunks =
  let nodes =
    List.filter_map
      (fun lines ->
         match lines with
         | [] -> None
         | [ single ] ->
           (match parse_atx_heading single with
            | Some (level, text) ->
              let safe =
                if strict then escape_all_markdown_syntax text
                else escape_html_hazards text
              in
              (match Draft_block.heading ~level ~text:[ Draft_block.Text safe ] with
               | Ok body -> Some { Draft_block_markdown.body; children = [] }
               | Error _ -> None)
            | None ->
              let safe = sanitize_paragraph_line ~strict single in
              (match Draft_block.paragraph [ Draft_block.Text safe ] with
               | Ok body -> Some { Draft_block_markdown.body; children = [] }
               | Error _ -> None))
         | _ :: _ :: _ ->
           let escape_cell =
             if strict then escape_all_markdown_syntax else escape_html_hazards
           in
           (match parse_table_chunk ~escape_cell lines with
            | Some tbl -> Some tbl
            | None ->
              let joined =
                List.map (sanitize_paragraph_line ~strict) lines
                |> List.filter (fun s -> s <> "")
                |> String.concat " "
              in
              if joined = "" then None
              else
                match Draft_block.paragraph [ Draft_block.Text joined ] with
                | Ok body -> Some { Draft_block_markdown.body; children = [] }
                | Error _ -> None))
      chunks
  in
  Draft_block_markdown.render nodes

let normalize_imported_markdown ~is_keeper raw =
  let cleaned = strip_utf8_bom raw |> normalize_newlines in
  if not (String.is_valid_utf_8 cleaned) then Error `Invalid_utf8
  else if String.trim cleaned = "" then Error `Empty
  else
    match Draft_block_markdown.parse ~is_keeper cleaned with
    | Ok (_ :: _) -> Ok cleaned
    | Ok [] -> Error `Empty
    | Error _ ->
      let chunks = split_blank_line_chunks cleaned in
      let stage2 = render_chunks_as_markdown ~strict:false chunks in
      (match Draft_block_markdown.parse ~is_keeper stage2 with
       | Ok (_ :: _) -> Ok stage2
       | Ok [] | Error _ ->
         let stage3 = render_chunks_as_markdown ~strict:true chunks in
         (match Draft_block_markdown.parse ~is_keeper stage3 with
          | Ok (_ :: _) -> Ok stage3
          | Ok [] | Error _ ->
            (match Draft_block.code cleaned with
             | Ok code_body ->
               let stage4 = Draft_block_markdown.render_body code_body in
               (match Draft_block_markdown.parse ~is_keeper stage4 with
                | Ok (_ :: _) -> Ok stage4
                | Ok [] ->
                  Error (`Unrenderable "code block fallback produced no blocks")
                | Error err ->
                  Error
                    (`Unrenderable
                       (Draft_block_markdown.parse_error_to_string err)))
             | Error err ->
               Error (`Unrenderable (Draft_block.body_error_to_string err)))))

let default_import_title ~filename ~format =
  let fallback =
    "Imported " ^ String.uppercase_ascii (Document_renderer.format_token format)
  in
  match filename with
  | None -> fallback
  | Some raw ->
    let trimmed = String.trim raw in
    if trimmed = "" then fallback
    else
      let stem = String.trim (Filename.remove_extension trimmed) in
      if stem = "" then trimmed else stem

let link_update_fields key = function
  | Published_artifact.Unspecified -> []
  | Published_artifact.Clear -> [ key, `Null ]
  | Published_artifact.Set value -> [ key, `String value ]

let pdf_error_response err =
  let refused = json_error ~status:(`Code 422) ~code:"document_refused" in
  match err with
  | Verification_pdf_inspection.Dependency_unavailable _ ->
    json_error ~status:`Service_unavailable ~code:"renderer_unavailable"
      "PDF tools are unavailable; run masc prerequisite-actions pdf-tools"
  | Verification_pdf_inspection.Command_failed _ -> refused "PDF inspection failed"
  | Verification_pdf_inspection.Invalid_output _ -> refused "PDF inspection produced invalid output"
  | Verification_pdf_inspection.Storage_failed _ -> refused "PDF inspection storage is unavailable"
  | Verification_pdf_inspection.Poppler_budget_spent _ -> refused "PDF inspection timed out"
  | Verification_pdf_inspection.Payload_budget_exceeded _
  | Verification_pdf_inspection.Too_many_pages _
  | Verification_pdf_inspection.Image_policy_rejected _
  | Verification_pdf_inspection.Rendered_bytes_exceeded _ ->
    refused (Verification_pdf_inspection.error_to_string err)

let default_pdf_extractor ~base_path ~bytes =
  Verification_pdf_inspection.extract_text ~base_path ~bytes ()

let import_draft
    ?runner
    ?(pdf_extractor = default_pdf_extractor)
    ?is_keeper
    ~config
    ~actor
    ~body
    () =
  match parse_json_with_workspace ~config ~body with
  | Error resp -> resp
  | Ok json ->
    let parsed =
      let* fields =
        exact_fields
          [ "attachment_id"; "title"; "summary"; "task_id"; "goal_id" ]
          json
      in
      let* attachment_id =
        match List.assoc_opt "attachment_id" fields with
        | Some (`String raw) ->
          let* _sha = Attachment_store.parse_id raw in
          Ok raw
        | Some _ | None ->
          Error "attachment_id must be a canonical att_<64hex> identifier"
      in
      let* title = opt_nonblank "title" fields in
      let* summary = opt_nonblank "summary" fields in
      let* task_id = parse_import_link_update "task_id" fields in
      let* goal_id = parse_import_link_update "goal_id" fields in
      Ok (attachment_id, title, summary, task_id, goal_id)
    in
    (match parsed with
     | Error msg ->
       json_error ~status:`Bad_request ~code:"invalid_draft_import" msg
     | Ok (attachment_id, title_opt, summary_opt, task_id, goal_id) ->
       let base_path = config.Workspace.base_path in
       let store = Attachment_store.create ~base_path in
       let loaded =
         Systhread_host.run ~label:"artifact-draft-import-attachment" (fun () ->
           match Attachment_store.get_meta store ~id:attachment_id with
           | Error _ -> Error transfer_storage_unavailable
           | Ok None ->
             Error
               (json_error ~status:`Not_found ~code:"attachment_not_found"
                  "attachment not found")
           | Ok (Some meta) ->
             (match meta.Attachment_store.retention with
              | Attachment_store.Ephemeral _ ->
                Error
                  (json_error ~status:`Not_found ~code:"attachment_not_found"
                     "attachment not found")
              | Attachment_store.Durable ->
                (match Attachment_store.get_bytes store ~id:attachment_id with
                 | Error _ -> Error transfer_storage_unavailable
                 | Ok None ->
                   Error
                     (json_error ~status:`Not_found ~code:"attachment_not_found"
                        "attachment not found")
                 | Ok (Some bytes) -> Ok (meta, bytes))))
       in
       (match loaded with
        | Error resp -> resp
        | Ok (meta, bytes) ->
          (match Media_format.detect bytes with
           | Media_format.Encrypted _ ->
             json_error ~status:(`Code 422) ~code:"unsupported_import_format"
               "encrypted documents cannot be imported into a draft"
           | Media_format.Unknown _ ->
             json_error ~status:(`Code 422) ~code:"unsupported_import_format"
               "attachment is not a supported document format for draft import"
           | Media_format.Document doc_fmt ->
             (* Text extraction runs directly on the Eio request fiber. *)
             let extracted =
               match doc_fmt with
               | Document_format.Pdf ->
                 (match pdf_extractor ~base_path ~bytes with
                  | Error err -> Error (pdf_error_response err)
                  | Ok pages ->
                    let non_empty =
                      List.mapi (fun idx p -> idx + 1, String.trim p) pages
                      |> List.filter (fun (_, p) -> p <> "")
                    in
                    (match non_empty with
                     | [] ->
                       Error
                         (json_error ~status:(`Code 422) ~code:"empty_document"
                            "document contains no extractable text")
                     | [ (_, single) ] -> Ok single
                     | many ->
                       Ok
                         (List.map
                            (fun (n, body_txt) ->
                               Printf.sprintf "## Page %d\n\n%s" n body_txt)
                            many
                          |> String.concat "\n\n")))
               | Document_format.Hwp
               | Document_format.Hwpx
               | Document_format.Doc
               | Document_format.Docx
               | Document_format.Xls
               | Document_format.Xlsx
               | Document_format.Ppt
               | Document_format.Pptx ->
                 (match
                    Document_renderer.get_extracted_text ?runner ~base_path
                      ~source_sha256:meta.sha256 ~format:doc_fmt
                      ~source_bytes:bytes ()
                  with
                  | Ok (text_md, _sha, _renderer) -> Ok text_md
                  | Error Document_renderer.Pdf_uses_builtin_reader ->
                    Error
                      (json_error ~status:(`Code 422)
                         ~code:"unsupported_import_format"
                         "PDF text uses builtin reader")
                  | Error (Document_renderer.Text_refused refusal) ->
                    Error (renderer_refusal_response refusal)
                  | Error (Document_renderer.Text_unavailable unavailable) ->
                    Error (renderer_unavailable_response unavailable))
             in
             (match extracted with
              | Error resp -> resp
              | Ok raw_text ->
                let is_keeper = resolve_is_keeper ?is_keeper config in
                (match normalize_imported_markdown ~is_keeper raw_text with
                 | Error `Empty ->
                   json_error ~status:(`Code 422) ~code:"empty_document"
                     "document contains no extractable text"
                 | Error `Invalid_utf8 ->
                   json_error ~status:(`Code 422) ~code:"document_refused"
                     "extracted document text is not valid UTF-8"
                 | Error (`Unrenderable msg) ->
                   json_error ~status:(`Code 422) ~code:"document_refused"
                     ("extracted document text cannot be represented as a markdown draft: " ^ msg)
                 | Ok normalized_md ->
                   let title =
                     match title_opt with
                     | Some t -> t
                     | None ->
                       default_import_title
                         ~filename:meta.Attachment_store.filename
                         ~format:doc_fmt
                   in
                   let summary =
                     match summary_opt with
                     | Some s -> s
                     | None ->
                       let label =
                         Option.value ~default:attachment_id
                           meta.Attachment_store.filename
                       in
                       Printf.sprintf "Imported from %s (%s)" label
                         (Document_renderer.format_token doc_fmt)
                   in
                   let pub_json =
                     `Assoc
                       ([ "title", `String title
                        ; "summary", `String summary
                        ; "format", `String "markdown"
                        ; "content", `String normalized_md
                        ]
                        @ link_update_fields "task_id" task_id
                        @ link_update_fields "goal_id" goal_id)
                   in
                   (match Published_artifact.request_of_json pub_json with
                    | Error msg ->
                      json_error ~status:`Bad_request ~code:"invalid_draft_import" msg
                    | Ok pub_req ->
                      let created =
                        Systhread_host.run ~label:"artifact-draft-import-publish" (fun () ->
                          match
                            Published_artifact_store.publish ~base_path
                              ~author:actor pub_req
                          with
                          | Error err -> Error (transfer_artifact_error_response err)
                          | Ok (art, pub_rev) ->
                            (match
                               Store.open_draft ~is_keeper ~base_path ~actor
                                 ~artifact_id:art.id ~revision:pub_rev.revision ()
                             with
                             | Error err ->
                               let base_resp = transfer_open_error_response err in
                               let extra =
                                 [ "artifact_id", `String art.id
                                 ; "revision", `Int pub_rev.revision
                                 ; "artifact",
                                   Published_artifact.summary_to_json ~id:art.id pub_rev
                                 ]
                               in
                               let json =
                                 match base_resp.json with
                                 | `Assoc fields ->
                                   let kept =
                                     List.filter
                                       (fun (k, _) -> not (List.mem_assoc k extra))
                                       fields
                                   in
                                   `Assoc (kept @ extra)
                                 | other -> other
                               in
                               Error { base_resp with json }
                             | Ok view -> Ok (art, pub_rev, view)))
                      in
                      (match created with
                       | Error resp -> resp
                       | Ok (art, pub_rev, view) ->
                         let mention_statuses =
                           Store.lookup_mention_statuses ~config
                             ~artifact_id:art.id ~threads:view.threads
                         in
                         { status = `Created
                         ; json =
                             `Assoc
                               [ "status", `String "imported"
                               ; "source_attachment_id", `String attachment_id
                               ; "source_format",
                                 `String (Document_renderer.format_token doc_fmt)
                               ; "artifact",
                                 Published_artifact.summary_to_json ~id:art.id pub_rev
                               ; "draft", full_view_json ~mention_statuses view
                               ]
                         })))))))

type post_subroute =
  | Sub_imports
  | Sub_saves of string
  | Sub_discussion of string
  | Sub_publications of string
  | Sub_exports of string

let draft_prefix = "/api/v1/artifact-drafts/"

let parse_get_artifact_id path =
  if not (String.starts_with ~prefix:draft_prefix path) then None
  else
    let rest =
      String.sub path (String.length draft_prefix)
        (String.length path - String.length draft_prefix)
    in
    if String.contains rest '/' || not (Published_artifact.valid_id rest) then
      None
    else Some rest

let parse_post_subroute path =
  if not (String.starts_with ~prefix:draft_prefix path) then None
  else
    let rest =
      String.sub path (String.length draft_prefix)
        (String.length path - String.length draft_prefix)
    in
    match String.split_on_char '/' rest with
    | [ "imports" ] -> Some Sub_imports
    | [ id; "saves" ] when Published_artifact.valid_id id -> Some (Sub_saves id)
    | [ id; "discussion" ] when Published_artifact.valid_id id ->
      Some (Sub_discussion id)
    | [ id; "publications" ] when Published_artifact.valid_id id ->
      Some (Sub_publications id)
    | [ id; "exports" ] when Published_artifact.valid_id id ->
      Some (Sub_exports id)
    | _ -> None

let parse_since_query request =
  match query_param request "since" with
  | None -> Ok None
  | Some raw ->
    (match int_of_string_opt raw with
     | Some n when n >= 0 -> Ok (Some n)
     | Some _ | None -> Error "since must be a non-negative integer")

let respond_operation ?cors request reqd response =
  respond_no_store_json_value ?cors ~status:response.status request reqd
    response.json

let add_routes router =
  router
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/artifact-drafts"
       (fun state actor request reqd ->
          let config = Mcp_server.workspace_config state in
          let cors = public_read_cors_headers request in
          Http.Request.read_body_async reqd (fun body ->
            respond_operation ~cors request reqd
              (open_draft ~config ~actor ~body ())))
  |> Server_route.prefix_get (Server_route.Token_permission Masc_domain.CanAdmin)
       draft_prefix
       (fun state _actor request reqd ->
          let config = Mcp_server.workspace_config state in
          let path = Http.Request.path request in
          match parse_get_artifact_id path, parse_since_query request with
          | None, (Ok _ | Error _) ->
            respond_operation request reqd
              (refusal Server_refusal.Code.(Draft Draft_route_not_found)
                 "artifact draft route not found")
          | Some _, Error msg ->
            respond_operation request reqd
              (refusal Server_refusal.Code.(Draft Invalid_draft_read) msg)
          | Some artifact_id, Ok since ->
            let generation = query_param request "generation" in
            respond_operation request reqd
              (read ~config ~artifact_id ~generation ~since))
  |> Server_route.prefix_post (Server_route.Token_permission Masc_domain.CanAdmin)
       draft_prefix
       (fun state actor request reqd ->
          let config = Mcp_server.workspace_config state in
          let cors = public_read_cors_headers request in
          let path = Http.Request.path request in
          match parse_post_subroute path with
          | None ->
            respond_operation ~cors request reqd
              (refusal Server_refusal.Code.(Draft Draft_route_not_found)
                 "artifact draft route not found")
          | Some subroute ->
            Http.Request.read_body_async reqd (fun body ->
              let response =
                match subroute with
                | Sub_imports ->
                  import_draft ~config ~actor ~body ()
                | Sub_saves artifact_id ->
                  save ~config ~actor ~artifact_id ~body ()
                | Sub_discussion artifact_id ->
                  discuss ~config ~actor ~artifact_id ~body ()
                | Sub_publications artifact_id ->
                  publish ~config ~actor ~artifact_id ~body
                | Sub_exports artifact_id ->
                  export_draft ~config ~actor ~artifact_id ~body ()
              in
              respond_operation ~cors request reqd response))
