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

(* The answer of every wiki search that has no words. *)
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
  | Error (Wiki_search.Pages_unavailable msg) ->
    error_result Env.Store_unavailable msg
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

let today_line now =
  let tm = Unix.localtime now in
  Wiki_page.Line.of_calendar_date
    ~year:(tm.tm_year + 1900)
    ~month:(tm.tm_mon + 1)
    ~day:tm.tm_mday
;;

let parse_line_field ~field value =
  Wiki_page.Line.of_string value
  |> Result.map_error (function
       | Wiki_page.Line.Blank -> field, Printf.sprintf "%s must not be blank" field
       | Wiki_page.Line.Spans_lines ->
         field, Printf.sprintf "%s must be a single line" field
       | Wiki_page.Line.Outer_whitespace ->
         field, Printf.sprintf "%s must not start or end with whitespace" field)
;;

let parse_tags_field fields =
  match List.assoc_opt "tags" fields with
  | None -> Ok None
  | Some (`List items) ->
    let rec loop acc = function
      | [] -> Ok (Some (List.rev acc))
      | `String raw :: rest ->
        (match Wiki_page.Tag.of_string raw with
         | Ok tag -> loop (tag :: acc) rest
         | Error problem ->
           let reason =
             match problem with
             | Wiki_page.Tag.Not_a_line Wiki_page.Line.Blank -> "must not be blank"
             | Wiki_page.Tag.Not_a_line Wiki_page.Line.Spans_lines ->
               "must not span lines"
             | Wiki_page.Tag.Not_a_line Wiki_page.Line.Outer_whitespace ->
               "must not have outer whitespace"
             | Wiki_page.Tag.Has_comma -> "must not contain a comma"
           in
           Error ("tags", Printf.sprintf "invalid tag %S: %s" raw reason))
      | _ :: _ -> Error ("tags", "tags must be a list of strings")
    in
    loop [] items
  | Some _ -> Error ("tags", "tags must be a list of strings")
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

let put_page_json ?(now = Time_compat.now ()) ~config ~actor ~slug ~body_str () =
  let base_path = config.Workspace.base_path in
  match Wiki_page_name.validate_page_name slug with
  | Error err ->
    error_result
      ~field:"slug"
      Env.Invalid_param
      (Wiki_page_name.page_name_error_to_string slug err)
  | Ok valid_slug ->
    (match Yojson.Safe.from_string body_str with
     | exception Yojson.Json_error msg ->
       error_result Env.Invalid_param ("invalid JSON: " ^ msg)
     | (`Assoc fields) ->
       let parsed =
         let open Result.Syntax in
         let* expected_sha256 = string_field_opt fields "expected_sha256" in
         let* expected_revision = int_field_opt fields "expected_revision" in
         let* raw_title = string_field_opt fields "title" in
         let* raw_summary = string_field_opt fields "summary" in
         let* raw_source = string_field_opt fields "source" in
         let* raw_body =
           match string_field_opt fields "body" with
           | Ok (Some b) -> Ok (Some b)
           | Ok None -> string_field_opt fields "body_markdown"
           | Error _ as err -> err
         in
         let* raw_note = string_field_opt fields "note" in
         let* tags = parse_tags_field fields in
         let* author_line =
           let actor_clean = String.trim actor in
           let actor_str = if String.equal actor_clean "" then "operator" else actor_clean in
           parse_line_field ~field:"actor" actor_str
         in
         let* title_line =
           match raw_title with
           | None -> Ok None
           | Some s -> Result.map Option.some (parse_line_field ~field:"title" s)
         in
         let* summary_line =
           match raw_summary with
           | None -> Ok None
           | Some s -> Result.map Option.some (parse_line_field ~field:"summary" s)
         in
         let* note_line =
           match raw_note with
           | None -> parse_line_field ~field:"note" "updated via HTTP API"
           | Some s -> parse_line_field ~field:"note" s
         in
         let* source_opt =
           match raw_source with
           | None -> Ok None
           | Some raw ->
             (match Wiki_page.source_of_string_opt raw with
              | Some src -> Ok (Some src)
              | None ->
                Error
                  ( "source"
                  , Printf.sprintf
                      "invalid source %S; expected one of: %s"
                      raw
                      (String.concat ", " Wiki_page.valid_source_strings) ))
         in
         let* body =
           match raw_body with
           | Some b when not (String.equal b "") -> Ok b
           | Some _ | None -> Error ("body", "body is required and must not be empty")
         in
         Ok
           ( expected_sha256
           , expected_revision
           , title_line
           , summary_line
           , source_opt
           , tags
           , body
           , note_line
           , author_line )
       in
       (match parsed with
        | Error (field, msg) -> error_result ~field Env.Validation_failed msg
        | Ok
            ( expected_sha256
            , expected_revision
            , title_line
            , summary_line
            , source_opt
            , tags
            , body
            , note_line
            , author_line ) ->
          let root = Tool_wiki.wiki_root ~base_path in
          (match Fs_compat.mkdir_p root with
           | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
           | exception exn ->
             error_result
               Env.Store_unavailable
               ("wiki directory error: " ^ Printexc.to_string exn)
           | () ->
             let lock_path = Filename.concat root ".wiki.lock" in
             (match
                File_lock_eio.with_durable_lock ~lock_path (fun () ->
                  let path = Tool_wiki.page_path ~base_path valid_slug in
                  let exists = Sys.file_exists path in
                  if exists
                  then (
                    match Wiki_pages.read_file_safe path with
                    | Error msg -> error_result Env.Store_unavailable msg
                    | Ok current_raw ->
                      let current_sha = Env.sha256_hex current_raw in
                      (match Wiki_page.parse_frontmatter current_raw with
                       | Error err ->
                         error_result
                           Env.Store_unavailable
                           ("existing page frontmatter is unreadable: "
                            ^ Wiki_page.frontmatter_error_to_string err)
                       | Ok current_fm ->
                         let cas_provided =
                           Option.is_some expected_sha256 || Option.is_some expected_revision
                         in
                         let cas_ok =
                           if not cas_provided
                           then false
                           else (
                             let sha_ok =
                               match expected_sha256 with
                               | None -> true
                               | Some exp ->
                                 String.equal (String.lowercase_ascii exp) current_sha
                             in
                             let rev_ok =
                               match expected_revision with
                               | None -> true
                               | Some exp -> exp = current_fm.revision
                             in
                             sha_ok && rev_ok)
                         in
                         if not cas_ok
                         then
                           error_result
                             Env.Conflict_cas
                             ~extra:
                               [ "current_sha256", `String current_sha
                               ; "current_revision", `Int current_fm.revision
                               ]
                             (if cas_provided
                              then "wiki page changed since last read"
                              else
                                "expected_sha256 or expected_revision is required when updating an existing wiki page")
                         else (
                           match source_opt with
                           | Some src when src <> current_fm.source ->
                             error_result
                               ~field:"source"
                               Env.Validation_failed
                               "source cannot change on update"
                           | Some _ | None ->
                             let next_rev = current_fm.revision + 1 in
                             let updated_day = today_line now in
                             let next_fm =
                               { current_fm with
                                 title = Option.value title_line ~default:current_fm.title
                               ; summary =
                                   Option.value summary_line ~default:current_fm.summary
                               ; revision = next_rev
                               ; tags = Option.value tags ~default:current_fm.tags
                               }
                             in
                             let rendered =
                               Wiki_page.render_page next_fm ~updated:updated_day ~body
                             in
                             (match Fs_compat.save_file_atomic path rendered with
                              | Error msg ->
                                error_result
                                  Env.Store_unavailable
                                  ("atomic write failed: " ^ msg)
                              | Ok () ->
                                let log_line =
                                  Wiki_journal.log_line
                                    ~time:(Unix.localtime now)
                                    ~action:Wiki_journal.Updated
                                    ~revision:next_rev
                                    ~page:valid_slug
                                    ~author:(author_line :> string)
                                    ~note:(note_line :> string)
                                in
                                let log_warning =
                                  match Wiki_journal.append_log ~wiki_root:root log_line with
                                  | Ok () -> None
                                  | Error msg -> Some ("log.md append failed: " ^ msg)
                                in
                                let index_warning =
                                  match Tool_wiki.read_index_entries ~base_path with
                                  | Error msg -> Some ("index scan failed: " ^ msg)
                                  | Ok entries ->
                                    (match Wiki_journal.write_index ~wiki_root:root entries with
                                     | Ok () -> None
                                     | Error msg -> Some ("index.md write failed: " ^ msg))
                                in
                                let new_sha = Env.sha256_hex rendered in
                                Audit_log.log_action
                                  config
                                  ~agent_id:(author_line :> string)
                                  ~action:(Audit_log.Custom "wiki_update")
                                  ~details:
                                    (`Assoc
                                      [ "slug", `String valid_slug
                                      ; "revision", `Int next_rev
                                      ; "before_sha256", `String current_sha
                                      ; "after_sha256", `String new_sha
                                      ])
                                  ~outcome:Audit_log.Success
                                  ();
                                Env.announce_v2_dataset
                                  ~dataset:"wiki"
                                  ~extra:
                                    [ "slug", `String valid_slug
                                    ; "revision", `Int next_rev
                                    ]
                                  ();
                                let media_refs, missing_media_refs =
                                  Wiki_link.page_media_references body
                                  |> Workspace_media.check_references ~base_path
                                in
                                let media_warning =
                                  match missing_media_refs with
                                  | [] -> None
                                  | missing ->
                                    Some
                                      ("referenced workspace media not found in store: "
                                       ^ String.concat ", " missing)
                                in
                                let warnings =
                                  List.filter_map
                                    Fun.id
                                    [ log_warning; index_warning; media_warning ]
                                in
                                let missing_media_field =
                                  match missing_media_refs with
                                  | [] -> []
                                  | missing ->
                                    [ ( "missing_media_refs"
                                      , `List (List.map (fun s -> `String s) missing) )
                                    ]
                                in
                                Ok
                                  (Env.ok
                                     ~now
                                     (`Assoc
                                       ([ "action", `String "updated"
                                        ; "slug", `String valid_slug
                                        ; "revision", `Int next_rev
                                        ; "sha256", `String new_sha
                                        ; ( "frontmatter"
                                          , Wiki_detail_page.frontmatter_to_json
                                              ~updated:(updated_day :> string)
                                              next_fm )
                                        ; ( "media_refs"
                                          , `List (List.map (fun s -> `String s) media_refs) )
                                        ; ( "warnings"
                                          , `List
                                              (List.map (fun w -> `String w) warnings) )
                                        ]
                                        @ missing_media_field)))))))
                  else (
                    (* Creating a new wiki page *)
                    match expected_sha256, expected_revision with
                    | Some _, _ | _, Some _ ->
                      error_result
                        Env.Conflict_cas
                        "cannot supply expected_sha256 or expected_revision when creating a new page"
                    | None, None ->
                      (match title_line, summary_line, source_opt with
                       | None, _, _ ->
                         error_result
                           ~field:"title"
                           Env.Validation_failed
                           "title is required when creating a new page"
                       | _, None, _ ->
                         error_result
                           ~field:"summary"
                           Env.Validation_failed
                           "summary is required when creating a new page"
                       | _, _, None ->
                         error_result
                           ~field:"source"
                           Env.Validation_failed
                           "source is required when creating a new page"
                       | Some title, Some summary, Some source ->
                         let day = today_line now in
                         let fm =
                           { Wiki_page.title
                           ; summary
                           ; source
                           ; author = author_line
                           ; created = day
                           ; revision = 1
                           ; tags = Option.value tags ~default:[]
                           }
                         in
                         let rendered = Wiki_page.render_page fm ~updated:day ~body in
                         (match Fs_compat.save_file_atomic path rendered with
                          | Error msg ->
                            error_result
                              Env.Store_unavailable
                              ("atomic write failed: " ^ msg)
                          | Ok () ->
                            let log_line =
                              Wiki_journal.log_line
                                ~time:(Unix.localtime now)
                                ~action:Wiki_journal.Created
                                ~revision:1
                                ~page:valid_slug
                                ~author:(author_line :> string)
                                ~note:(summary :> string)
                            in
                            let log_warning =
                              match Wiki_journal.append_log ~wiki_root:root log_line with
                              | Ok () -> None
                              | Error msg -> Some ("log.md append failed: " ^ msg)
                            in
                            let index_warning =
                              match Tool_wiki.read_index_entries ~base_path with
                              | Error msg -> Some ("index scan failed: " ^ msg)
                              | Ok entries ->
                                (match Wiki_journal.write_index ~wiki_root:root entries with
                                 | Ok () -> None
                                 | Error msg -> Some ("index.md write failed: " ^ msg))
                            in
                            let new_sha = Env.sha256_hex rendered in
                            Audit_log.log_action
                              config
                              ~agent_id:(author_line :> string)
                              ~action:(Audit_log.Custom "wiki_create")
                              ~details:
                                (`Assoc
                                  [ "slug", `String valid_slug
                                  ; "revision", `Int 1
                                  ; "after_sha256", `String new_sha
                                  ])
                              ~outcome:Audit_log.Success
                              ();
                            Env.announce_v2_dataset
                              ~dataset:"wiki"
                              ~extra:[ "slug", `String valid_slug; "revision", `Int 1 ]
                              ();
                            let media_refs, missing_media_refs =
                              Wiki_link.page_media_references body
                              |> Workspace_media.check_references ~base_path
                            in
                            let media_warning =
                              match missing_media_refs with
                              | [] -> None
                              | missing ->
                                Some
                                  ("referenced workspace media not found in store: "
                                   ^ String.concat ", " missing)
                            in
                            let warnings =
                              List.filter_map
                                Fun.id
                                [ log_warning; index_warning; media_warning ]
                            in
                            let missing_media_field =
                              match missing_media_refs with
                              | [] -> []
                              | missing ->
                                [ ( "missing_media_refs"
                                  , `List (List.map (fun s -> `String s) missing) )
                                ]
                            in
                            Ok
                              (Env.ok
                                 ~now
                                 (`Assoc
                                   ([ "action", `String "created"
                                    ; "slug", `String valid_slug
                                    ; "revision", `Int 1
                                    ; "sha256", `String new_sha
                                    ; ( "frontmatter"
                                      , Wiki_detail_page.frontmatter_to_json ~updated:(day :> string) fm )
                                    ; ( "media_refs"
                                      , `List (List.map (fun s -> `String s) media_refs) )
                                    ; ( "warnings"
                                      , `List (List.map (fun w -> `String w) warnings) )
                                    ]
                                    @ missing_media_field)))))))
              with
              | Ok res -> res
              | Error err ->
                error_result
                  Env.Store_unavailable
                  ("wiki lock failed: " ^ File_lock_eio.durable_lock_error_to_string err))))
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
