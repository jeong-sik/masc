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

let json_error ~status ~code ?(extra = []) message =
  { status
  ; json =
      `Assoc (("error", `String message) :: ("code", `String code) :: extra)
  }

let ok json = { status = `OK; json }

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
    match Yojson.Safe.from_string body with
    | json -> Ok json
    | exception Yojson.Json_error _ ->
      Error (json_error ~status:`Bad_request ~code:"invalid_json" "invalid JSON body")
  in
  match Workspace.validate_expected_workspace ~config json with
  | Ok cleaned -> Ok cleaned
  | Error err ->
    let status, payload = Server_refusal.expected_workspace_error err in
    Error { status; json = payload }

let exact_fields allowed = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if List.length names <> List.length (List.sort_uniq String.compare names) then
      Error "duplicate JSON fields"
    else if List.exists (fun n -> not (List.mem n allowed)) names then
      Error "unknown JSON field"
    else Ok fields
  | _ -> Error "expected a JSON object"

let req_int ~min key fields =
  match List.assoc_opt key fields with
  | Some (`Int n) when n >= min && Int64.of_int n <= 9_007_199_254_740_991L ->
    Ok n
  | _ -> Error (Printf.sprintf "%s must be an integer >= %d" key min)

let opt_nonblank key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) when String.trim s <> "" && String.is_valid_utf_8 s ->
    Ok (Some s)
  | Some _ -> Error (key ^ " must be a nonblank UTF-8 string")

let parse_link_update key fields =
  match List.assoc_opt key fields with
  | None -> Ok Published_artifact.Unspecified
  | Some `Null -> Ok Published_artifact.Clear
  | Some (`String s) when String.trim s <> "" && String.is_valid_utf_8 s ->
    Ok (Published_artifact.Set s)
  | Some _ -> Error (key ^ " must be null or a nonblank UTF-8 string")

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
    ; "next_request_id", `String (Random_id.uuid_v7 ())
    ]

let artifact_error_response err =
  let json, status =
    Server_routes_http_routes_published_artifacts.error_response err
  in
  { status; json }

let open_error_response = function
  | Store.Open_invalid msg ->
    json_error ~status:`Bad_request ~code:"invalid_draft_open" msg
  | Store.Html_publication ->
    json_error ~status:(`Code 422) ~code:"html_publication"
      (Store.open_error_message Store.Html_publication)
  | Store.Open_publication_moved { latest } as err ->
    json_error ~status:`Conflict ~code:"publication_moved"
      ~extra:[ "status", `String "publication_moved"; "latest", `Int latest ]
      (Store.open_error_message err)
  | Store.Unsupported_markdown { line; structure } as err ->
    json_error ~status:(`Code 422) ~code:"unsupported_markdown"
      ~extra:
        [ "line", `Int line
        ; "structure",
          `String (Draft_block_markdown.unsupported_structure_to_string structure)
        ]
      (Store.open_error_message err)
  | Store.Open_parse_error msg ->
    json_error ~status:(`Code 422) ~code:"invalid_markdown_body" msg
  | Store.Open_artifact_error err -> artifact_error_response err
  | Store.Open_unavailable msg ->
    json_error ~status:`Service_unavailable ~code:"draft_unavailable" msg
  | Store.Open_commit_uncertain ->
    json_error ~status:`Service_unavailable ~code:"draft_commit_uncertain"
      (Store.open_error_message Store.Open_commit_uncertain)

let read_error_response = function
  | Store.Read_invalid msg ->
    json_error ~status:`Bad_request ~code:"invalid_draft_read" msg
  | Store.Read_missing ->
    json_error ~status:`Not_found ~code:"draft_not_found"
      (Store.read_error_message Store.Read_missing)
  | Store.Read_generation_changed target as err ->
    json_error ~status:`Conflict ~code:"draft_generation_changed"
      ~extra:[ "target", Draft.target_to_json target ]
      (Store.read_error_message err)
  | Store.Read_unavailable msg ->
    json_error ~status:`Service_unavailable ~code:"draft_unavailable" msg

let discuss_error_response = function
  | Store.Discuss_invalid msg ->
    json_error ~status:`Bad_request ~code:"invalid_draft_discussion" msg
  | Store.Discuss_missing ->
    json_error ~status:`Not_found ~code:"draft_not_found"
      (Store.discuss_error_message Store.Discuss_missing)
  | Store.Discuss_generation_changed target as err ->
    json_error ~status:`Conflict ~code:"draft_generation_changed"
      ~extra:[ "target", Draft.target_to_json target ]
      (Store.discuss_error_message err)
  | Store.Discuss_conflict msg ->
    json_error ~status:`Conflict ~code:"draft_discussion_conflict" msg
  | Store.Discuss_anchor_unavailable state as err ->
    json_error ~status:`Conflict ~code:"draft_anchor_unavailable"
      ~extra:[ "anchor_state", Discussion.anchor_state_to_json state ]
      (Store.discuss_error_message err)
  | Store.Discuss_unavailable msg ->
    json_error ~status:`Service_unavailable ~code:"draft_unavailable" msg
  | Store.Discuss_commit_uncertain ->
    json_error ~status:`Service_unavailable ~code:"draft_commit_uncertain"
      (Store.discuss_error_message Store.Discuss_commit_uncertain)

let open_draft ?is_keeper ~config ~actor ~body () =
  match parse_json_with_workspace ~config ~body with
  | Error resp -> resp
  | Ok json ->
    let parsed =
      let* fields = exact_fields [ "artifact_id"; "revision" ] json in
      let* artifact_id =
        match List.assoc_opt "artifact_id" fields with
        | Some (`String id) when Published_artifact.valid_id id -> Ok id
        | _ -> Error "artifact_id must be a valid published artifact id"
      in
      let* revision = req_int ~min:1 "revision" fields in
      Ok (artifact_id, revision)
    in
    (match parsed with
     | Error msg -> json_error ~status:`Bad_request ~code:"invalid_draft_open" msg
     | Ok (artifact_id, revision) ->
       let is_keeper = resolve_is_keeper ?is_keeper config in
       match
         Eio_unix.run_in_systhread (fun () ->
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
    json_error ~status:`Bad_request ~code:"invalid_draft_read"
      "invalid artifact id"
  else
    match
      Eio_unix.run_in_systhread (fun () ->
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
    json_error ~status:`Bad_request ~code:"invalid_draft_save"
      "invalid artifact id"
  else
    match parse_json_with_workspace ~config ~body with
    | Error resp -> resp
    | Ok json ->
      let is_keeper = resolve_is_keeper ?is_keeper config in
      match Draft.save_of_author_json ~is_keeper json with
      | Error msg ->
        json_error ~status:`Bad_request ~code:"invalid_draft_save" msg
      | Ok save_req ->
        if not (String.equal save_req.target.artifact_id artifact_id) then
          json_error ~status:`Bad_request ~code:"invalid_draft_save"
            "target.artifact_id must match request path"
        else
          let res =
            Eio_unix.run_in_systhread (fun () ->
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
    json_error ~status:`Bad_request ~code:"invalid_draft_discussion"
      "invalid artifact id"
  else
    match parse_json_with_workspace ~config ~body with
    | Error resp -> resp
    | Ok json ->
      let is_keeper = resolve_is_keeper ?is_keeper config in
      let parsed =
        let* fields = exact_fields [ "target"; "request" ] json in
        let* target_json =
          match List.assoc_opt "target" fields with
          | Some j -> Ok j
          | None -> Error "discussion requires target"
        in
        let* target = Draft.target_of_json target_json in
        let* () =
          if String.equal target.artifact_id artifact_id then Ok ()
          else Error "target.artifact_id must match request path"
        in
        let* req_json =
          match List.assoc_opt "request" fields with
          | Some j -> Ok j
          | None -> Error "discussion requires request"
        in
        let* request = Discussion.request_of_author_json ~is_keeper req_json in
        Ok (target, request)
      in
      (match parsed with
       | Error msg ->
         json_error ~status:`Bad_request ~code:"invalid_draft_discussion" msg
       | Ok (target, request) ->
         match
           Eio_unix.run_in_systhread (fun () ->
             Store.discuss ~is_keeper ~actor_is_keeper:false
               ~base_path:config.Workspace.base_path ~actor ~target request)
         with
         | Error err -> discuss_error_response err
         | Ok { view; event; replayed } ->
           (* Mention broadcast and status lookup use Workspace_broadcast / Backend
              which run on the Eio request fiber, never inside run_in_systhread. *)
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
    json_error ~status:`Bad_request ~code:"invalid_draft_publish"
      "invalid artifact id"
  else
    match parse_json_with_workspace ~config ~body with
    | Error resp -> resp
    | Ok json ->
      let parsed =
        let* fields =
          exact_fields
            [ "target"; "draft_revision"; "title"; "summary"; "task_id"; "goal_id" ]
            json
        in
        let* target_json =
          match List.assoc_opt "target" fields with
          | Some j -> Ok j
          | None -> Error "publish requires target"
        in
        let* target = Draft.target_of_json target_json in
        let* () =
          if String.equal target.artifact_id artifact_id then Ok ()
          else Error "target.artifact_id must match request path"
        in
        let* draft_revision = req_int ~min:0 "draft_revision" fields in
        let* title = opt_nonblank "title" fields in
        let* summary = opt_nonblank "summary" fields in
        let* task_id = parse_link_update "task_id" fields in
        let* goal_id = parse_link_update "goal_id" fields in
        Ok (target, draft_revision, title, summary, task_id, goal_id)
      in
      (match parsed with
       | Error msg ->
         json_error ~status:`Bad_request ~code:"invalid_draft_publish" msg
       | Ok (target, draft_revision, title, summary, task_id, goal_id) ->
         match
           Eio_unix.run_in_systhread (fun () ->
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
           json_error ~status:`Conflict ~code:"publication_moved"
             ~extra:[ "status", `String "publication_moved"; "latest", `Int latest ]
             (Printf.sprintf
                "artifact was published externally (latest revision %d)" latest)
         | Store.Base_uncertain { publication } ->
           json_error ~status:`Service_unavailable ~code:"base_uncertain"
             ~extra:
               [ "status", `String "base_uncertain"
               ; "publication", `Int publication
               ]
             (Printf.sprintf
                "publication revision %d succeeded, but draft base update did not complete; retry the identical publish request"
                publication)
         | Store.Publish_invalid msg ->
           json_error ~status:`Bad_request ~code:"invalid_draft_publish" msg
         | Store.Publish_missing ->
           json_error ~status:`Not_found ~code:"draft_not_found"
             "shared draft not found"
         | Store.Publish_generation_changed current_target ->
           json_error ~status:`Conflict ~code:"draft_generation_changed"
             ~extra:
               [ "status", `String "generation_changed"
               ; "target", Draft.target_to_json current_target
               ]
             "shared draft generation changed; reopen the document"
         | Store.Publish_artifact_error err -> artifact_error_response err
         | Store.Publish_unavailable msg ->
           json_error ~status:`Service_unavailable ~code:"draft_unavailable" msg)

type post_subroute =
  | Sub_saves of string
  | Sub_discussion of string
  | Sub_publications of string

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
    | [ id; "saves" ] when Published_artifact.valid_id id -> Some (Sub_saves id)
    | [ id; "discussion" ] when Published_artifact.valid_id id ->
      Some (Sub_discussion id)
    | [ id; "publications" ] when Published_artifact.valid_id id ->
      Some (Sub_publications id)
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
              (json_error ~status:`Not_found ~code:"draft_route_not_found"
                 "artifact draft route not found")
          | Some _, Error msg ->
            respond_operation request reqd
              (json_error ~status:`Bad_request ~code:"invalid_draft_read" msg)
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
              (json_error ~status:`Not_found ~code:"draft_route_not_found"
                 "artifact draft route not found")
          | Some subroute ->
            Http.Request.read_body_async reqd (fun body ->
              let response =
                match subroute with
                | Sub_saves artifact_id ->
                  save ~config ~actor ~artifact_id ~body ()
                | Sub_discussion artifact_id ->
                  discuss ~config ~actor ~artifact_id ~body ()
                | Sub_publications artifact_id ->
                  publish ~config ~actor ~artifact_id ~body
              in
              respond_operation ~cors request reqd response))
