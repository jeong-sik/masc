module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope

let error_result ?field ?extra code message =
  Error (Env.error_status code, Env.error_json ?field ?extra ~code message)
;;

let string_field_opt fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some _ -> Error (name, Printf.sprintf "%s must be a string" name)
;;

let digest_field_opt fields name =
  match string_field_opt fields name with
  | Ok None -> Ok None
  | Ok (Some text) ->
    Agent_core_sha256.of_hex text
    |> Result.map Option.some
    |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
      name, Printf.sprintf "%s must be 64 lowercase hex characters" name)
  | Error _ as error -> error
;;

let int_field_opt fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some _ -> Error (name, Printf.sprintf "%s must be an integer" name)
;;

let request_of_fields fields =
  let open Result.Syntax in
  let* expected_sha256 = digest_field_opt fields "expected_sha256" in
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
    | missing ->
      [ "missing_media_refs"
      , Json_encode.string_list (List.map Agent_core_sha256.to_hex missing) ]
  in
  Env.ok ~now
    (`Assoc
      ([ "action", `String action
       ; "slug", `String saved.slug
       ; "revision", `Int saved.revision
       ; "sha256", `String (Agent_core_sha256.to_hex saved.sha256)
       ; ( "frontmatter"
         , Wiki_detail_page.frontmatter_to_json
             ~updated:(saved.updated :> string) saved.frontmatter )
       ; ( "media_refs"
         , Json_encode.string_list (List.map Agent_core_sha256.to_hex saved.media_refs) )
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
                 [ Option.map (fun value -> "current_sha256", `String (Agent_core_sha256.to_hex value))
                     conflict.current_sha256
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
