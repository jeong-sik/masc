open Result.Syntax

type provider =
  | Github
  | Linear

type http_post =
  url:string ->
  headers:(string * string) list ->
  body:string ->
  (int * string, string) result

type credential_source =
  | Repositories_token
  | Keeper_identity of string

type github_request = {
  repo_slug : string;
  events : string list;
  credential : credential_source;
}

type linear_scope =
  | All_public_teams
  | One_team of string

type linear_request = {
  keeper : string;
  scope : linear_scope;
  resource_types : string list;
  label : string option;
}

type linear_team = {
  id : string;
  key : string;
  name : string;
}

type registration_receipt = {
  provider : provider;
  remote_id : string;
  target_label : string;
  endpoint_url : string;
  events : string list;
  active : bool;
  manage_url : string option;
}

type register_error =
  | Invalid_request of string
  | Public_https_required of string
  | Declaration_changed
  | Forbidden of string
  | Binding_error of string
  | Credential_unavailable of string
  | Duplicate_webhook of string
  | Github_creation_unconfirmed of { status : int; reason : string }
  | Remote_rejected of { status : int; message : string }
  | Transport_failed of string

let provider_to_string = function
  | Github -> "github"
  | Linear -> "linear"
;;

let register_error_to_string = function
  | Invalid_request msg -> msg
  | Public_https_required msg -> msg
  | Declaration_changed ->
    "webhook declaration changed on disk; refresh and retry registration"
  | Forbidden msg -> msg
  | Binding_error msg -> msg
  | Credential_unavailable msg -> msg
  | Duplicate_webhook msg -> msg
  | Github_creation_unconfirmed { reason; _ } ->
    Printf.sprintf
      "GitHub에서 Webhook을 이미 만들었을 수 있습니다. 다시 시도하기 전에 저장소의 Settings → Webhooks에서 수신 주소를 확인하세요. (%s)"
      reason
  | Remote_rejected { message; _ } -> message
  | Transport_failed msg -> msg
;;

let receipt_to_json (r : registration_receipt) =
  `Assoc
    [ "provider", `String (provider_to_string r.provider)
    ; "remote_id", `String r.remote_id
    ; "target_label", `String r.target_label
    ; "endpoint_url", `String r.endpoint_url
    ; "events", `List (List.map (fun s -> `String s) r.events)
    ; "active", `Bool r.active
    ; ( "manage_url"
      , match r.manage_url with
        | Some url -> `String url
        | None -> `Null )
    ]
;;

let github_api_base = "https://api.github.com"
let linear_graphql_url = "https://api.linear.app/graphql"
let linear_provider_id = "linear"

let github_allowed_events =
  [ "push"
  ; "pull_request"
  ; "issues"
  ; "issue_comment"
  ; "pull_request_review"
  ; "pull_request_review_comment"
  ; "release"
  ; "workflow_run"
  ; "check_run"
  ; "check_suite"
  ; "discussion"
  ; "star"
  ; "fork"
  ; "create"
  ; "delete"
  ]
;;

let github_default_events = [ "push"; "pull_request"; "issues" ]

let linear_allowed_resource_types =
  [ "Issue"
  ; "Comment"
  ; "Project"
  ; "Cycle"
  ; "IssueLabel"
  ; "Reaction"
  ; "ProjectUpdate"
  ; "Document"
  ; "Customer"
  ]
;;

let linear_default_resource_types = [ "Issue"; "Comment" ]

let dedup_preserve_order items =
  let seen = Hashtbl.create (List.length items) in
  List.filter
    (fun item ->
       if Hashtbl.mem seen item
       then false
       else (
         Hashtbl.add seen item ();
         true))
    items
;;

let is_safe_webhook_component value =
  value <> ""
  && value <> "."
  && value <> ".."
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true
         | _ -> false)
       value
;;

let build_public_webhook_url ~public_origin ~installation_id ~binding_id =
  if not (is_safe_webhook_component installation_id)
  then Error "installation_id contains invalid characters"
  else if not (is_safe_webhook_component binding_id)
  then Error "binding_id contains invalid characters"
  else (
    let trimmed = Host_address.trim_trailing_slashes (String.trim public_origin) in
    match Server_request_authority.parse_serialized_origin trimmed with
    | Ok ({ Http_origin.scheme = Http_origin.Https; authority } as origin)
      when authority.port <> Some 0 && Server_request_authority.is_public_dns_host authority.host ->
      let canonical = Server_request_authority.serialized_origin_to_string origin in
      Ok
        (Printf.sprintf
           "%s/api/v1/lane-webhooks/%s/%s"
           canonical
           (Uri.pct_encode installation_id)
           (Uri.pct_encode binding_id))
    | Ok { Http_origin.scheme = Http_origin.Https | Http_origin.Http; _ }
    | Error `Malformed ->
      Error "public HTTPS origin is required (loopback, HTTP, and IP literals are not accepted)")
;;

let validate_github_owner owner =
  let len = String.length owner in
  len >= 1
  && len <= 39
  && owner.[0] <> '-'
  && owner.[len - 1] <> '-'
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' -> true
         | _ -> false)
       owner
;;

let validate_github_repo repo =
  let len = String.length repo in
  len >= 1
  && len <= 100
  && repo <> "."
  && repo <> ".."
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true
         | _ -> false)
       repo
;;

let validate_github_repo_slug raw =
  let trimmed = String.trim raw in
  match String.split_on_char '/' trimmed with
  | [ owner; repo ] when validate_github_owner owner && validate_github_repo repo ->
    Ok (owner, repo)
  | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ ->
    Error "GitHub repository must be a valid owner/repo slug"
;;

let validate_allowlisted ~kind ~allowed ~defaults items =
  let cleaned =
    items
    |> List.map String.trim
    |> List.filter (fun s -> s <> "")
    |> dedup_preserve_order
  in
  let chosen = if cleaned = [] then defaults else cleaned in
  match List.find_opt (fun item -> not (List.mem item allowed)) chosen with
  | Some invalid -> Error (Printf.sprintf "unsupported %s value: %s" kind invalid)
  | None -> Ok chosen
;;

let validate_github_events events =
  validate_allowlisted
    ~kind:"GitHub event"
    ~allowed:github_allowed_events
    ~defaults:github_default_events
    events
;;

let validate_linear_resource_types resource_types =
  validate_allowlisted
    ~kind:"Linear resource type"
    ~allowed:linear_allowed_resource_types
    ~defaults:linear_default_resource_types
    resource_types
;;

let validate_linear_team_id raw =
  let trimmed = String.trim raw in
  let len = String.length trimmed in
  if len >= 1
     && len <= 128
     && String.for_all
          (function
            | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' -> true
            | _ -> false)
          trimmed
  then Ok trimmed
  else Error "Linear team_id is invalid"
;;

let linear_scope ~team_id ~all_public_teams =
  match team_id, all_public_teams with
  | None, true -> Ok All_public_teams
  | Some raw, false ->
    let+ team = validate_linear_team_id raw in
    One_team team
  | Some _, true -> Error "team_id and all_public_teams = true cannot be used together"
  | None, false -> Error "Linear webhook registration requires a team_id or all_public_teams = true"
;;

let truncate_utf8 ~max_bytes s =
  let len = String.length s in
  if len <= max_bytes
  then s
  else (
    let rec walk pos =
      if pos >= len
      then pos
      else (
        let dec = String.get_utf_8_uchar s pos in
        let step = Uchar.utf_decode_length dec in
        if step <= 0 || pos + step > max_bytes
        then pos
        else walk (pos + step))
    in
    String.sub s 0 (walk 0))
;;

let sanitize_label ~fallback raw_opt =
  let cleaned =
    match raw_opt with
    | None -> ""
    | Some raw ->
      String.trim raw
      |> String.map (fun c -> if Char.code c < 32 || Char.code c = 127 then ' ' else c)
      |> String.trim
  in
  let chosen = if cleaned = "" then fallback else cleaned in
  truncate_utf8 ~max_bytes:80 chosen
;;

let contains_secret ~secrets text =
  List.exists
    (fun secret ->
       let slen = String.length secret in
       let tlen = String.length text in
       if slen < 4 || slen > tlen
       then false
       else (
         let rec scan i =
           if i + slen > tlen
           then false
           else if String.sub text i slen = secret
           then true
           else scan (i + 1)
         in
         scan 0))
    secrets
;;

let sanitize_remote_message ~secrets raw =
  let flat =
    raw
    |> String.map (fun c ->
         if c = '\r' || c = '\n' || c = '\t' || Char.code c < 32 || Char.code c = 127
         then ' '
         else c)
    |> String.trim
  in
  if flat = "" || contains_secret ~secrets flat
  then None
  else if String.length flat > 200
  then Some (truncate_utf8 ~max_bytes:200 flat ^ "...")
  else Some flat
;;

let sanitize_transport_error ~prefix ~secrets raw =
  match sanitize_remote_message ~secrets raw with
  | Some detail -> prefix ^ ": " ^ detail
  | None -> prefix
;;

let default_http_post ~url ~headers ~body =
  Masc_http_client.post_sync
    ?clock:(Eio_context.get_clock_opt ())
    ~timeout_sec:15.0
    ~url
    ~headers
    ~body
    ()
;;

let github_headers ~token =
  [ "Authorization", "Bearer " ^ token
  ; "Accept", "application/vnd.github+json"
  ; "X-GitHub-Api-Version", "2022-11-28"
  ; "User-Agent", "masc-mcp"
  ; "Content-Type", "application/json"
  ]
;;

let linear_headers ~token =
  let auth_value =
    if String.starts_with ~prefix:"lin_api_" token then token else "Bearer " ^ token
  in
  [ "Authorization", auth_value
  ; "Content-Type", "application/json"
  ; "User-Agent", "masc-mcp"
  ]
;;

let extract_github_error_details body =
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields ->
      let msg =
        match List.assoc_opt "message" fields with
        | Some (`String s) -> [ s ]
        | Some _ | None -> []
      in
      let errors =
        match List.assoc_opt "errors" fields with
        | Some (`List items) ->
          List.filter_map
            (function
              | `Assoc ef ->
                (match List.assoc_opt "message" ef with
                 | Some (`String s) -> Some s
                 | Some _ | None -> None)
              | `String s -> Some s
              | _ -> None)
            items
        | Some _ | None -> []
      in
      msg @ errors
    | _ -> []
  with
  | Yojson.Json_error _ -> []
;;

let is_duplicate_hook_message details =
  List.exists
    (fun s ->
       let lower = String.lowercase_ascii s in
       let rec has needle i =
         let nlen = String.length needle in
         if i + nlen > String.length lower
         then false
         else if String.sub lower i nlen = needle
         then true
         else has needle (i + 1)
       in
       has "already exists" 0 || has "duplicate" 0)
    details
;;

let parse_github_hook_response ~owner ~repo ~endpoint_url ~fallback_events body =
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields ->
      let remote_id =
        match List.assoc_opt "id" fields with
        | Some (`Int i) -> Ok (string_of_int i)
        | Some (`Intlit s) -> Ok s
        | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
        | Some _ | None -> Error "GitHub response omitted webhook id"
      in
      let+ id_str = remote_id in
      let active =
        match List.assoc_opt "active" fields with
        | Some (`Bool b) -> b
        | Some _ | None -> true
      in
      let events =
        match List.assoc_opt "events" fields with
        | Some (`List items) ->
          let parsed =
            List.filter_map
              (function
                | `String s -> Some s
                | _ -> None)
              items
          in
          if parsed = [] then fallback_events else parsed
        | Some _ | None -> fallback_events
      in
      { provider = Github
      ; remote_id = id_str
      ; target_label = owner ^ "/" ^ repo
      ; endpoint_url
      ; events
      ; active
      ; manage_url =
          Some (Printf.sprintf "https://github.com/%s/%s/settings/hooks/%s" owner repo id_str)
      }
    | _ -> Error "GitHub returned a non-object webhook response"
  with
  | Yojson.Json_error _ -> Error "GitHub returned invalid JSON"
;;

let handle_github_response ~secrets ~owner ~repo ~endpoint_url ~events ~status ~body =
  if status >= 200 && status < 300
  then
    parse_github_hook_response ~owner ~repo ~endpoint_url ~fallback_events:events body
    |> Result.map_error (fun reason -> Github_creation_unconfirmed { status; reason })
  else (
    let details = extract_github_error_details body in
    match status with
    | 401 ->
      Error
        (Remote_rejected
           { status; message = "GitHub 인증 토큰이 만료되었거나 유효하지 않습니다." })
    | 403 | 404 ->
      Error
        (Remote_rejected
           { status
           ; message =
               "저장소에 Webhook을 등록할 권한(admin:repo_hook 또는 Repository webhooks: write)이 없거나 저장소를 찾을 수 없습니다."
           })
    | 422 when is_duplicate_hook_message details ->
      Error
        (Duplicate_webhook
           "이 GitHub 저장소에 동일한 Webhook URL이 이미 등록되어 있습니다.")
    | _ ->
      let detail =
        String.concat "; " details
        |> sanitize_remote_message ~secrets
        |> Option.value ~default:(Printf.sprintf "GitHub API returned HTTP %d" status)
      in
      Error (Remote_rejected { status; message = detail }))
;;

let github_payload_json ~endpoint_url ~secret ~events =
  `Assoc
    [ "name", `String "web"
    ; "active", `Bool true
    ; "events", `List (List.map (fun s -> `String s) events)
    ; ( "config"
      , `Assoc
          [ "url", `String endpoint_url
          ; "content_type", `String "json"
          ; "secret", `String secret
          ; "insecure_ssl", `String "0"
          ] )
    ]
;;

let register_github_direct ?(http_post = default_http_post) ~token ~repo_slug
    ~endpoint_url ~secret ~events () =
  let* owner, repo =
    validate_github_repo_slug repo_slug
    |> Result.map_error (fun m -> Invalid_request m)
  in
  let* validated_events =
    validate_github_events events
    |> Result.map_error (fun m -> Invalid_request m)
  in
  let url = Printf.sprintf "%s/repos/%s/%s/hooks" github_api_base owner repo in
  let payload =
    Yojson.Safe.to_string (github_payload_json ~endpoint_url ~secret ~events:validated_events)
  in
  match http_post ~url ~headers:(github_headers ~token) ~body:payload with
  | Error msg ->
    Error
      (Transport_failed
         (sanitize_transport_error ~prefix:"GitHub API request failed" ~secrets:[ secret; token ] msg))
  | Ok (status, body) ->
    handle_github_response
      ~secrets:[ secret; token ]
      ~owner
      ~repo
      ~endpoint_url
      ~events:validated_events
      ~status
      ~body
;;

let linear_teams_query =
  "query MascLinearWebhookTeams { teams(first: 50) { nodes { id key name } } }"
;;

let linear_webhook_create_mutation =
  "mutation MascWebhookCreate($input: WebhookCreateInput!) { webhookCreate(input: $input) { success webhook { id url enabled label resourceTypes } } }"
;;

let extract_graphql_errors json =
  match Json_util.assoc_member_opt "errors" json with
  | Some (`List items) ->
    List.filter_map
      (function
        | `Assoc fields ->
          (match List.assoc_opt "message" fields with
           | Some (`String s) -> Some s
           | Some _ | None -> None)
        | _ -> None)
      items
  | Some _ | None -> []
;;

let list_linear_teams ?(http_post = default_http_post) ~token () =
  let payload =
    Yojson.Safe.to_string (`Assoc [ "query", `String linear_teams_query ])
  in
  match http_post ~url:linear_graphql_url ~headers:(linear_headers ~token) ~body:payload with
  | Error msg ->
    Error
      (sanitize_transport_error ~prefix:"Linear API request failed" ~secrets:[ token ] msg)
  | Ok (status, body) ->
    if status < 200 || status >= 300
    then Error (Printf.sprintf "Linear API returned HTTP %d" status)
    else (
      try
        let json = Yojson.Safe.from_string body in
        match extract_graphql_errors json with
        | err :: _ ->
          let safe =
            sanitize_remote_message ~secrets:[ token ] err
            |> Option.value ~default:"Linear GraphQL query failed"
          in
          Error safe
        | [] ->
          let nodes =
            Option.bind
              (Option.bind
                 (Json_util.assoc_member_opt "data" json)
                 (Json_util.assoc_member_opt "teams"))
              (Json_util.assoc_member_opt "nodes")
          in
          (match nodes with
           | Some (`List rows) ->
             let parse_team = function
               | `Assoc fields ->
                 let string_field name =
                   match List.assoc_opt name fields with
                   | Some (`String s) -> Some s
                   | Some _ | None -> None
                 in
                 (match string_field "id", string_field "key", string_field "name" with
                  | Some id, Some key, Some name -> Some { id; key; name }
                  | None, _, _ | Some _, None, _ | Some _, Some _, None -> None)
               | _ -> None
             in
             Ok (List.filter_map parse_team rows)
           | Some _ | None -> Error "Linear response omitted data.teams.nodes")
      with
      | Yojson.Json_error _ -> Error "Linear returned invalid JSON")
;;

let register_linear_direct ?(http_post = default_http_post) ~token ~endpoint_url
    ~secret ~scope ~resource_types ~label () =
  let* validated_types =
    validate_linear_resource_types resource_types
    |> Result.map_error (fun m -> Invalid_request m)
  in
  let scope_field, target_label =
    match scope with
    | All_public_teams -> ("allPublicTeams", `Bool true), "Linear (모든 공개 팀)"
    | One_team id -> ("teamId", `String id), Printf.sprintf "Linear team %s" id
  in
  let input =
    `Assoc
      [ "url", `String endpoint_url
      ; "secret", `String secret
      ; "enabled", `Bool true
      ; "label", `String label
      ; "resourceTypes", `List (List.map (fun s -> `String s) validated_types)
      ; scope_field
      ]
  in
  let body_json =
    `Assoc
      [ "query", `String linear_webhook_create_mutation
      ; "variables", `Assoc [ "input", input ]
      ]
  in
  let secrets = [ secret; token ] in
  match
    http_post
      ~url:linear_graphql_url
      ~headers:(linear_headers ~token)
      ~body:(Yojson.Safe.to_string body_json)
  with
  | Error msg ->
    Error
      (Transport_failed
         (sanitize_transport_error ~prefix:"Linear API request failed" ~secrets msg))
  | Ok (status, body) ->
    if status = 401 || status = 403
    then
      Error
        (Remote_rejected
           { status
           ; message = "Linear 인증 토큰이 만료되었거나 Webhook 생성 권한(admin)이 없습니다."
           })
    else (
      let parsed_json =
        try Some (Yojson.Safe.from_string body) with
        | Yojson.Json_error _ -> None
      in
      let gql_errors =
        match parsed_json with
        | Some json -> extract_graphql_errors json
        | None -> []
      in
      match gql_errors with
      | _ :: _ as errs ->
        if is_duplicate_hook_message errs
        then
          Error
            (Duplicate_webhook
               "Linear에 동일한 Webhook URL이 이미 등록되어 있습니다.")
        else (
          let detail =
            String.concat "; " errs
            |> sanitize_remote_message ~secrets
            |> Option.value ~default:"Linear GraphQL webhookCreate failed"
          in
          Error (Remote_rejected { status; message = detail }))
      | [] ->
        if status < 200 || status >= 300
        then
          Error
            (Remote_rejected
               { status; message = Printf.sprintf "Linear API returned HTTP %d" status })
        else (
          match parsed_json with
          | None ->
            Error (Remote_rejected { status; message = "Linear returned invalid JSON" })
          | Some json ->
            let created =
              Option.bind
                (Json_util.assoc_member_opt "data" json)
                (Json_util.assoc_member_opt "webhookCreate")
            in
            (match created with
             | Some (`Assoc fields) ->
               let success =
                 match List.assoc_opt "success" fields with
                 | Some (`Bool b) -> b
                 | Some _ | None -> false
               in
               (match success with
                | false ->
                  Error
                    (Remote_rejected
                       { status; message = "Linear webhookCreate reported success = false" })
                | true ->
                  (match List.assoc_opt "webhook" fields with
                   | Some (`Assoc wh) ->
                     (match List.assoc_opt "id" wh with
                      | Some (`String remote_id) when String.trim remote_id <> "" ->
                        let active =
                          match List.assoc_opt "enabled" wh with
                          | Some (`Bool b) -> b
                          | Some _ | None -> true
                        in
                        let events =
                          match List.assoc_opt "resourceTypes" wh with
                          | Some (`List items) ->
                            let parsed =
                              List.filter_map
                                (function
                                  | `String s -> Some s
                                  | _ -> None)
                                items
                            in
                            if parsed = [] then validated_types else parsed
                          | Some _ | None -> validated_types
                        in
                        Ok
                          { provider = Linear
                          ; remote_id = String.trim remote_id
                          ; target_label
                          ; endpoint_url
                          ; events
                          ; active
                          ; manage_url = Some "https://linear.app/settings/api"
                          }
                      | Some _ | None ->
                        Error
                          (Remote_rejected
                             { status; message = "Linear webhookCreate response omitted webhook.id" }))
                   | Some _ | None ->
                     Error
                       (Remote_rejected
                          { status; message = "Linear webhookCreate response omitted webhook object" })))
             | Some _ | None ->
               Error
                 (Remote_rejected
                    { status; message = "Linear response omitted data.webhookCreate" }))))
;;

(* No declaration and no login were both read. Neither is a login that could
   not be read, which is the [Error] of [linear_login]. *)
type linear_login =
  | Linear_token of string
  | Linear_not_connected
  | Linear_not_declared

(* The Keeper's own login, or the shared one it uses. *)
let linear_login ~base_path ~keeper_name =
  match Keeper_oauth_declarations.find linear_provider_id with
  | None -> Ok Linear_not_declared
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) -> Error problem
  | Some (Keeper_oauth_declarations.Declared provider) ->
    Keeper_login_files.token_now ~base_path ~keeper_name ~provider
      ~account:Keeper_oauth_account.default
    |> Result.map (function
      | Some token -> Linear_token (String.trim token)
      | None -> Linear_not_connected)
;;

let keeper_has_github_host_token ~config ~keeper_name =
  match
    Keeper_github_login_lane.credential
      ~config
      ~keeper_name
      ~hostname:Server_repository_pulls.default_github_host
  with
  | Ok (Keeper_github_login_lane.Host_token _) -> true
  | Ok (Keeper_github_login_lane.Endpoint_login _) | Error _ -> false
;;

let resolve_authoritative_endpoint_url ~installation_id ~binding_id =
  match Server_webhook_tunnel.effective_public_https_origin () with
  | None ->
    Error
      (Public_https_required
         "외부 서비스에 자동 등록하려면 먼저 공개 HTTPS 주소(위 1클릭 터널 또는 runtime.toml의 transport.http_base_url)가 필요합니다.")
  | Some public_origin ->
    build_public_webhook_url ~public_origin ~installation_id ~binding_id
    |> Result.map_error (fun msg -> Public_https_required msg)
;;

let resolve_binding_secret ~config ~installation_id ~binding_id ~expected_source_revision
    ~allow_keeper ~expected_protocol =
  match
    Lane_webhook_binding.read_inbound_secret_for_remote_registration
      ~config
      ~installation_id
      ~binding_id
      ~expected_source_revision
      ~allow_keeper
  with
  | Error err -> Error (Binding_error (Lane_webhook_binding.error_to_string err))
  | Ok `Declaration_changed -> Error Declaration_changed
  | Ok `Forbidden -> Error (Forbidden "not authorized to register this webhook binding")
  | Ok (`Authorized (inbound, secret)) ->
    let conn = Lane_webhook_binding.inbound_connection inbound in
    if conn.protocol = expected_protocol
    then Ok secret
    else
      Error
        (Invalid_request
           (Printf.sprintf
              "binding protocol %s does not match requested remote provider"
              (Lane_webhook_config.protocol_to_string conn.protocol)))
;;

let register_github ?(http_post = default_http_post) ~config ~installation_id
    ~binding_id ~expected_source_revision ~allow_keeper ~(request : github_request) () =
  let* () =
    match request.credential with
    | Repositories_token -> Ok ()
    | Keeper_identity keeper_name ->
      if allow_keeper keeper_name
      then Ok ()
      else Error (Forbidden "not authorized to use that Keeper's GitHub identity")
  in
  let* owner, repo =
    validate_github_repo_slug request.repo_slug
    |> Result.map_error (fun m -> Invalid_request m)
  in
  let* validated_events =
    validate_github_events request.events
    |> Result.map_error (fun m -> Invalid_request m)
  in
  let* endpoint_url = resolve_authoritative_endpoint_url ~installation_id ~binding_id in
  let* secret =
    resolve_binding_secret
      ~config
      ~installation_id
      ~binding_id
      ~expected_source_revision
      ~allow_keeper
      ~expected_protocol:Lane_webhook_config.Github_v1
  in
  match request.credential with
  | Repositories_token ->
    let path = Printf.sprintf "/repos/%s/%s/hooks" owner repo in
    let body_json =
      github_payload_json ~endpoint_url ~secret ~events:validated_events
    in
    let in_memory_repo_post ~url ~token ~body =
      let body_str = Yojson.Safe.to_string body in
      match http_post ~url ~headers:(github_headers ~token) ~body:body_str with
      | Error msg ->
        Error
          (sanitize_transport_error
             ~prefix:"GitHub API request failed"
             ~secrets:[ secret; token ]
             msg)
      | Ok (status, resp_body) ->
        let safe_body =
          if (status < 200 || status >= 300)
             && contains_secret ~secrets:[ secret; token ] resp_body
          then ""
          else resp_body
        in
        Ok
          { Server_repository_pulls.status
          ; body = safe_body
          ; rate_limit_remaining = None
          ; rate_limit_reset = None
          ; retry_after_s = None
          }
    in
    (match Server_repository_pulls.rest_post ~http_post:in_memory_repo_post ~config ~path ~body:body_json with
     | Error (Server_repository_pulls.Reader_not_ready _) ->
       Error
         (Credential_unavailable
            "서버 [repositories] github_token_file 토큰이 준비되지 않았습니다.")
     | Error (Server_repository_pulls.Reader_host_not_github host) ->
       Error
         (Credential_unavailable
            (Printf.sprintf "자동 등록은 github.com만 지원합니다 (현재 설정: %s)." host))
     | Error (Server_repository_pulls.Rest_transport_failed msg) ->
       Error (Transport_failed msg)
     | Ok resp ->
       handle_github_response
         ~secrets:[ secret ]
         ~owner
         ~repo
         ~endpoint_url
         ~events:validated_events
         ~status:resp.status
         ~body:resp.body)
  | Keeper_identity keeper_name ->
    (match
       Systhread_host.run ~label:"webhook-github-selection" (fun () ->
         Keeper_github_login_lane.credential
           ~config
           ~keeper_name
           ~hostname:Server_repository_pulls.default_github_host)
     with
     | Ok (Keeper_github_login_lane.Host_token token) ->
       register_github_direct
         ~http_post
         ~token
         ~repo_slug:(owner ^ "/" ^ repo)
         ~endpoint_url
         ~secret
         ~events:validated_events
         ()
     | Ok (Keeper_github_login_lane.Endpoint_login _) ->
       Error
         (Credential_unavailable
            (Printf.sprintf
               "Keeper %s의 GitHub 로그인은 원격 SSH 엔드포인트에만 있어 호스트에서 Webhook을 자동 등록할 수 없습니다."
               keeper_name))
     | Error err ->
       Error
         (Credential_unavailable
            (Printf.sprintf
               "Keeper %s의 GitHub 로그인을 읽을 수 없습니다: %s"
               keeper_name
               (Keeper_github_login_lane.credential_error_to_string err))))
;;

let register_linear ?(http_post = default_http_post) ~config ~installation_id
    ~binding_id ~expected_source_revision ~allow_keeper ~(request : linear_request) () =
  if not (allow_keeper request.keeper)
  then Error (Forbidden "not authorized to use that Keeper's Linear identity")
  else (
    let* endpoint_url = resolve_authoritative_endpoint_url ~installation_id ~binding_id in
    let* secret =
      resolve_binding_secret
        ~config
        ~installation_id
        ~binding_id
        ~expected_source_revision
        ~allow_keeper
        ~expected_protocol:Lane_webhook_config.Linear_v1
    in
    match
      Systhread_host.run ~label:"webhook-linear-selection" (fun () ->
        linear_login ~base_path:config.Workspace.base_path ~keeper_name:request.keeper)
    with
    | Error detail ->
      Error
        (Credential_unavailable
           (Printf.sprintf
              "Keeper %s의 Linear 로그인을 읽지 못했습니다: %s"
              request.keeper
              detail))
    | Ok Linear_not_declared ->
      Error (Credential_unavailable "이 작업 공간에 Linear 연동 선언이 없습니다.")
    | Ok Linear_not_connected ->
      Error
        (Credential_unavailable
           (Printf.sprintf
              "Keeper %s에 Linear가 연결되어 있지 않습니다. Keeper Identity에서 먼저 Linear를 연결하세요."
              request.keeper))
    | Ok (Linear_token token) ->
      let label =
        sanitize_label
          ~fallback:(Printf.sprintf "MASC (%s/%s)" installation_id binding_id)
          request.label
      in
      register_linear_direct
        ~http_post
        ~token
        ~endpoint_url
        ~secret
        ~scope:request.scope
        ~resource_types:request.resource_types
        ~label
        ())
;;

;;

(* One damaged shared file stops the read for every Keeper, so a reason is
   said once, after the Keepers it is about. *)
let unread_credentials = function
  | [] -> None
  | _ :: _ as unread ->
    List.sort_uniq String.compare (List.map snd unread)
    |> List.map (fun reason ->
      let keepers =
        List.filter_map
          (fun (keeper_name, detail) ->
             if String.equal detail reason then Some keeper_name else None)
          unread
      in
      Printf.sprintf "Keeper %s: %s" (String.concat ", " keepers) reason)
    |> String.concat "; "
    |> Option.some
;;

let targets_json ?(http_post = default_http_post) ~config ~protocol ~keepers
    ~linear_keeper_for_teams () =
  let public_origin = Server_webhook_tunnel.effective_public_https_origin () in
  let sorted_keepers = List.sort_uniq String.compare keepers in
  match protocol with
  | Lane_webhook_config.Github_v1 ->
    (* Batch the local inventory on one worker. No provider call runs here. *)
    Systhread_host.run ~label:"webhook-github-targets" @@ fun () ->
    let repos =
      match Repo_store.load_all ~base_path:config.Workspace.base_path with
      | Error _ -> []
      | Ok { Repo_store.repositories = items; unreadable = _ } ->
        let seen = Hashtbl.create (List.length items) in
        List.filter_map
          (fun (repo : Repo_manager_types.repository) ->
             match Server_repository_pulls.github_slug_of_remote (repo.url :> string) with
             | None -> None
             | Some slug ->
               let key = String.lowercase_ascii slug in
               if Hashtbl.mem seen key
               then None
               else (
                 Hashtbl.add seen key ();
                 Some
                   (`Assoc
                     [ "slug", `String slug
                     ; "name", `String repo.name
                     ; "id", `String repo.id
                     ])))
          items
    in
    let repo_token_label = "서버 Repositories 토큰 (runtime.toml)" in
    let repo_cred, credentials_error =
      match Server_repository_pulls.reader_state ~config with
      | Repository_pulls.Reader_ready ->
        ( [ `Assoc
              [ "kind", `String "repositories_token"
              ; "keeper", `Null
              ; "label", `String repo_token_label
              ]
          ]
        , None )
      | Repository_pulls.Reader_not_declared -> [], None
      | Repository_pulls.Reader_declaration_invalid reason ->
        [], Some (repo_token_label ^ ": " ^ reason)
      | Repository_pulls.Reader_token_unreadable error ->
        [], Some (repo_token_label ^ ": " ^ Repository_pulls.token_file_error_to_string error)
    in
    let keeper_creds =
      List.filter_map
        (fun keeper_name ->
           if keeper_has_github_host_token ~config ~keeper_name
           then
             Some
               (`Assoc
                 [ "kind", `String "keeper"
                 ; "keeper", `String keeper_name
                 ; "label", `String (Printf.sprintf "Keeper %s (GitHub CLI)" keeper_name)
                 ])
           else None)
        sorted_keepers
    in
    `Assoc
      [ "supported", `Bool true
      ; "provider", `String "github"
      ; "protocol", `String "github_v1"
      ; "public_origin", Json_encode.string_opt public_origin
      ; "repositories", `List repos
      ; "credentials", `List (repo_cred @ keeper_creds)
      ; "credentials_error", Json_encode.string_opt credentials_error
      ; "default_events", `List (List.map (fun s -> `String s) github_default_events)
      ; "available_events", `List (List.map (fun s -> `String s) github_allowed_events)
      ; "teams", `List []
      ; "teams_error", `Null
      ]
  | Lane_webhook_config.Linear_v1 ->
    let reads =
      Systhread_host.run ~label:"webhook-linear-targets" (fun () ->
        List.map
          (fun keeper_name ->
             keeper_name, linear_login ~base_path:config.Workspace.base_path ~keeper_name)
          sorted_keepers)
    in
    let keeper_tokens =
      List.filter_map
        (function
          | keeper_name, Ok (Linear_token token) -> Some (keeper_name, token)
          | _, (Ok (Linear_not_connected | Linear_not_declared) | Error _) -> None)
        reads
    in
    let credentials_error =
      List.filter_map
        (function
          | keeper_name, Error detail -> Some (keeper_name, detail)
          | _, Ok _ -> None)
        reads
      |> unread_credentials
    in
    let credentials =
      List.map
        (fun (keeper_name, _) ->
           `Assoc
             [ "kind", `String "keeper"
             ; "keeper", `String keeper_name
             ; "label", `String (Printf.sprintf "Keeper %s (Linear OAuth)" keeper_name)
             ])
        keeper_tokens
    in
    let chosen_for_teams =
      match linear_keeper_for_teams with
      | Some wanted ->
        List.find_opt (fun (k, _) -> String.equal k wanted) keeper_tokens
      | None ->
        (match keeper_tokens with
         | first :: _ -> Some first
         | [] -> None)
    in
    let teams, teams_error =
      match chosen_for_teams with
      | None -> [], None
      | Some (_, token) ->
        (match list_linear_teams ~http_post ~token () with
         | Ok list -> list, None
         | Error msg -> [], Some msg)
    in
    `Assoc
      [ "supported", `Bool true
      ; "provider", `String "linear"
      ; "protocol", `String "linear_v1"
      ; "public_origin", Json_encode.string_opt public_origin
      ; "repositories", `List []
      ; "credentials", `List credentials
      ; "credentials_error", Json_encode.string_opt credentials_error
      ; ( "default_events"
        , `List (List.map (fun s -> `String s) linear_default_resource_types) )
      ; ( "available_events"
        , `List (List.map (fun s -> `String s) linear_allowed_resource_types) )
      ; ( "teams"
        , `List
            (List.map
               (fun (t : linear_team) ->
                  `Assoc
                    [ "id", `String t.id
                    ; "key", `String t.key
                    ; "name", `String t.name
                    ])
               teams) )
      ; "teams_error", Json_encode.string_opt teams_error
      ]
  | Lane_webhook_config.Masc_v1
  | Lane_webhook_config.Standard_v1
  | Lane_webhook_config.Stripe_v1
  | Lane_webhook_config.Slack_v1
  | Lane_webhook_config.Discord_v1
  | Lane_webhook_config.Cloudevents_v1
  | Lane_webhook_config.Cloudevents_hmac_v1
  | Lane_webhook_config.Vercel_v1
  | Lane_webhook_config.Hmac_sha256_v1
  | Lane_webhook_config.Bearer_v1 ->
    `Assoc
      [ "supported", `Bool false
      ; "provider", `Null
      ; "protocol", `String (Lane_webhook_config.protocol_to_string protocol)
      ; "public_origin", Json_encode.string_opt public_origin
      ; "repositories", `List []
      ; "credentials", `List []
      ; "credentials_error", `Null
      ; "default_events", `List []
      ; "available_events", `List []
      ; "teams", `List []
      ; "teams_error", `Null
      ]
;;
