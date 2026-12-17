module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope

type sort_order = Wiki_index_page.sort_order =
  | Sort_title
  | Sort_updated
  | Sort_rank

let sort_order_of_string = Wiki_index_page.sort_order_of_string

let error_result ?field ?extra code message =
  Error (Env.error_status code, Env.error_json ?field ?extra ~code message)
;;

let search_without_words =
  ( Env.error_status Env.Invalid_param
  , Env.error_json ~field:"q" ~code:Env.Invalid_param "query parameter q is required" )
;;

let list_json ?now ?tag ?source ?(sort = Sort_title) ~base_path () =
  match Wiki_index_page.read ?tag ?source ~sort ~base_path () with
  | Error (Wiki_index_page.Unavailable msg) -> error_result Env.Store_unavailable msg
  | Ok index -> Ok (Env.ok ?now (Wiki_index_page.to_json index))
;;

let log_json ?now ?limit ?before_idx ?page ~base_path () =
  match Wiki_log_page.read ?limit ?before_idx ?page ~base_path () with
  | Error msg -> error_result Env.Store_unavailable msg
  | Ok log -> Ok (Env.ok ?now (Wiki_log_page.to_json log))
;;

let search_json ?now ?limit ~base_path ~query () =
  match Wiki_search.search ?limit ~base_path ~query () with
  | Error Wiki_search.Blank_query -> Error search_without_words
  | Error (Wiki_search.Pages_unavailable msg) -> error_result Env.Store_unavailable msg
  | Ok found -> Ok (Env.ok ?now (Wiki_search.to_json found))
;;

let lint_json ?now ?page ~base_path () =
  match Wiki_lint_page.read ?page ~base_path () with
  | Error (Wiki_lint_page.Invalid_page msg) ->
    error_result ~field:"page" Env.Invalid_param msg
  | Error (Wiki_lint_page.Unavailable msg) -> error_result Env.Store_unavailable msg
  | Ok lint -> Ok (Env.ok ?now (Wiki_lint_page.to_json lint))
;;

let get_page_json ?now ~base_path ~slug () =
  match Wiki_detail_page.read ~base_path ~slug with
  | Error (Wiki_detail_page.Invalid_slug msg) ->
    error_result ~field:"slug" Env.Invalid_param msg
  | Error (Wiki_detail_page.Not_found msg) -> error_result Env.Not_found msg
  | Error (Wiki_detail_page.Unreadable msg | Wiki_detail_page.Unavailable msg) ->
    error_result Env.Store_unavailable msg
  | Ok page -> Ok (Env.ok ?now (Wiki_detail_page.to_json page))
;;

let string_field_opt fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some _ -> Error (name, Printf.sprintf "%s must be a string" name)
;;

let int_field_opt fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some _ -> Error (name, Printf.sprintf "%s must be an integer" name)
;;

let request_of_fields fields =
  let open Result.Syntax in
  let* expected_sha256 = string_field_opt fields "expected_sha256" in
  let* expected_revision = int_field_opt fields "expected_revision" in
  let* title = string_field_opt fields "title" in
  let* summary = string_field_opt fields "summary" in
  let* raw_source = string_field_opt fields "source" in
  let* source =
    match raw_source with
    | None -> Ok None
    | Some raw ->
      (match Wiki_page.source_of_string_opt raw with
       | Some source -> Ok (Some source)
       | None ->
         Error
           ( "source"
           , Printf.sprintf "invalid source %S; expected one of: %s" raw
               (String.concat ", " Wiki_page.valid_source_strings) ))
  in
  let* body =
    match string_field_opt fields "body" with
    | Ok (Some value) -> Ok value
    | Ok None ->
      (match string_field_opt fields "body_markdown" with
       | Ok (Some value) -> Ok value
       | Ok None -> Ok ""
       | Error _ as error -> error)
    | Error _ as error -> error
  in
  let* note = string_field_opt fields "note" in
  let* tags =
    match List.assoc_opt "tags" fields with
    | None -> Ok None
    | Some (`List items) ->
      let rec loop acc = function
        | [] -> Ok (Some (List.rev acc))
        | `String raw :: rest -> loop (raw :: acc) rest
        | _ -> Error ("tags", "tags must be a list of strings")
      in
      loop [] items
    | Some _ -> Error ("tags", "tags must be a list of strings")
  in
  Ok { Wiki_page_save.expected_sha256; expected_revision; title; summary; source; tags; body; note }
;;

let saved_json ~now (saved : Wiki_page_save.saved) =
  let action =
    match saved.action with
    | Wiki_page_save.Created -> "created"
    | Wiki_page_save.Updated -> "updated"
  in
  let missing_media_field =
    match saved.missing_media_refs with
    | [] -> []
    | missing -> [ "missing_media_refs", `List (List.map (fun value -> `String value) missing) ]
  in
  Env.ok ~now
    (`Assoc
      ([ "action", `String action
       ; "slug", `String saved.slug
       ; "revision", `Int saved.revision
       ; "sha256", `String saved.sha256
       ; ( "frontmatter"
         , Wiki_detail_page.frontmatter_to_json
             ~updated:(saved.updated :> string) saved.frontmatter )
       ; "media_refs", `List (List.map (fun value -> `String value) saved.media_refs)
       ; "warnings", `List (List.map (fun value -> `String value) saved.warnings)
       ]
       @ missing_media_field))
;;

let put_page_json ?(now = Time_compat.now ()) ~config ~actor ~slug ~body_str () =
  match Wiki_page_name.validate_page_name slug with
  | Error err ->
    error_result ~field:"slug" Env.Invalid_param
      (Wiki_page_name.page_name_error_to_string slug err)
  | Ok valid_slug ->
    (match Yojson.Safe.from_string body_str with
     | exception Yojson.Json_error msg ->
       error_result Env.Invalid_param ("invalid JSON: " ^ msg)
     | `Assoc fields ->
       (match request_of_fields fields with
        | Error (field, message) -> error_result ~field Env.Validation_failed message
        | Ok request ->
          (match Wiki_page_save.save ~now ~config ~actor ~slug:valid_slug request with
           | Wiki_page_save.Saved saved -> Ok (saved_json ~now saved)
           | Wiki_page_save.Conflict_cas conflict ->
             let extra =
               List.filter_map Fun.id
                 [ Option.map (fun value -> "current_sha256", `String value) conflict.current_sha256
                 ; Option.map (fun value -> "current_revision", `Int value) conflict.current_revision
                 ]
             in
             error_result Env.Conflict_cas ~extra conflict.message
           | Wiki_page_save.Validation_failed { kind; field; message } ->
             let code =
               match kind with
               | Wiki_page_save.Invalid_param -> Env.Invalid_param
               | Wiki_page_save.Validation_failed -> Env.Validation_failed
             in
             error_result ?field code message
           | Wiki_page_save.Unavailable message -> error_result Env.Store_unavailable message))
     | _ -> error_result Env.Invalid_param "request body must be a JSON object")
;;

let respond_result ~req reqd = function
  | Ok json -> Http.Response.json_value ~compress:true ~request:req json reqd
  | Error (status, json) ->
    Http.Response.json_value ~status ~compress:true ~request:req json reqd
;;

let wiki_slug_prefix = "/api/v1/wiki/"

let extract_slug req =
  match Server_utils.extract_path_param ~prefix:wiki_slug_prefix (Http.Request.path req) with
  | None -> None
  | Some raw ->
    let decoded = Uri.pct_decode raw |> String.trim in
    if String.equal decoded "" || String.contains decoded '/'
    then None
    else Some decoded
;;

let add_routes router =
  router
  |> Server_route.get
       (Server_route.Permission Masc_domain.CanReadState)
       "/api/v1/wiki"
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let tag =
            Server_utils.query_param req "tag"
            |> Option.map String.trim
            |> Fun.flip Option.bind (fun s -> if String.equal s "" then None else Some s)
          in
          let source_res =
            match Server_utils.query_param req "source" with
            | None -> Ok None
            | Some raw ->
              let trimmed = String.trim raw in
              if String.equal trimmed ""
              then Ok None
              else (
                match Wiki_page.source_of_string_opt trimmed with
                | Some src -> Ok (Some src)
                | None ->
                  error_result
                    ~field:"source"
                    Env.Invalid_param
                    (Printf.sprintf
                       "unknown wiki source %S; valid: %s"
                       trimmed
                       (String.concat ", " Wiki_page.valid_source_strings)))
          in
          let sort_res =
            match Server_utils.query_param req "sort" with
            | None -> Ok Sort_title
            | Some raw ->
              (match sort_order_of_string raw with
               | Some s -> Ok s
               | None ->
                 error_result
                   ~field:"sort"
                   Env.Invalid_param
                   (Printf.sprintf "unknown sort %S; valid: title, updated, rank" raw))
          in
          let result =
            match source_res, sort_res with
            | Error err, _ | _, Error err -> Error err
            | Ok source, Ok sort ->
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                list_json ?tag ?source ~sort ~base_path ())
          in
          respond_result ~req reqd result)
  |> Server_route.get
       (Server_route.Permission Masc_domain.CanReadState)
       "/api/v1/wiki/log"
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let limit =
            Server_utils.int_query_param req "limit" ~default:Wiki_log_page.default_limit
          in
          let before_idx_res =
            match Server_utils.query_param req "before_idx" with
            | None -> Ok None
            | Some raw ->
              (match int_of_string_opt (String.trim raw) with
               | Some n when n >= 0 -> Ok (Some n)
               | Some _ | None ->
                 error_result
                   ~field:"before_idx"
                   Env.Invalid_param
                   "before_idx must be a non-negative integer")
          in
          let page =
            Server_utils.query_param req "page"
            |> Option.map String.trim
            |> Fun.flip Option.bind (fun s -> if String.equal s "" then None else Some s)
          in
          let result =
            match before_idx_res with
            | Error err -> Error err
            | Ok before_idx ->
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                log_json ~limit ?before_idx ?page ~base_path ())
          in
          respond_result ~req reqd result)
  |> Server_route.get
       (Server_route.Permission Masc_domain.CanReadState)
       "/api/v1/wiki/search"
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let query =
            match Server_utils.query_param req "q" with
            | Some q -> q
            | None ->
              Option.value ~default:"" (Server_utils.query_param req "query")
          in
          let limit =
            Server_utils.int_query_param req "limit" ~default:Wiki_search.default_limit
          in
          let result =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              search_json ~limit ~base_path ~query ())
          in
          respond_result ~req reqd result)
  |> Server_route.get
       (Server_route.Permission Masc_domain.CanReadState)
       "/api/v1/wiki/lint"
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let page =
            Server_utils.query_param req "page"
            |> Option.map String.trim
            |> Fun.flip Option.bind (fun s -> if String.equal s "" then None else Some s)
          in
          let result =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              lint_json ?page ~base_path ())
          in
          respond_result ~req reqd result)
  |> Server_route.prefix_get
       (Server_route.Permission Masc_domain.CanReadState)
       wiki_slug_prefix
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let result =
            match extract_slug req with
            | None ->
              error_result ~field:"slug" Env.Invalid_param "wiki page slug is required"
            | Some slug ->
              Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                get_page_json ~base_path ~slug ())
          in
          respond_result ~req reqd result)
  |> Server_route.prefix_put
       (Server_route.Token_permission Masc_domain.CanAdmin)
       wiki_slug_prefix
       (fun state actor req reqd ->
          Http.Request.read_body_async reqd (fun body_str ->
            let config = Mcp_server.workspace_config state in
            let result =
              match extract_slug req with
              | None ->
                error_result ~field:"slug" Env.Invalid_param "wiki page slug is required"
              | Some slug ->
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  put_page_json ~config ~actor ~slug ~body_str ())
            in
            respond_result ~req reqd result))
;;
