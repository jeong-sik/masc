(* See the interface. *)

let ( let* ) = Result.bind

type provider =
  | Google
  | Github
  | Slack

type refusal =
  | Google_client_refused of Login_client.environment_error
  | Github_client_refused of Login_client.environment_error
  | Slack_client_refused of Login_client.environment_error
  | Client_secret_file_refused of
      { provider : provider
      ; path : string
      ; error : Runtime_api_key_file.file_error
      }
  | Redirect_not_the_callback of
      { provider : provider
      ; callback_path : string
      ; redirect_path : string
      }
  | Redirect_not_on_the_base_url of
      { provider : provider
      ; base_url_origin : string
      ; redirect_origin : string
      }
  | Redirect_not_read of
      { provider : provider
      ; redirect_uri : string
      }

let provider_name = function
  | Google -> "google"
  | Github -> "github"
  | Slack -> "slack"
;;

type disabled_reason =
  | Not_configured
  | Secret_env_missing of { env_var : string }
  | Secret_file_unreadable of
      { path : string
      ; error : Runtime_api_key_file.file_error
      }
  | Client_id_empty
  | Client_secret_empty of { env_var : string option }
  | Redirect_uri_not_https
  | Redirect_uri_malformed
  | Redirect_uri_callback_mismatch of
      { expected_path : string
      ; actual_path : string
      }
  | Redirect_uri_origin_mismatch of
      { base_url_origin : string
      ; redirect_origin : string
      }

(* What the file of a [client_secret_file] fails, after its path. The check
   is the one of every credential file ({!Runtime_api_key_file.read_file}). *)
let secret_file_error_sentence = function
  | Runtime_api_key_file.Relative_path -> "is not an absolute path"
  | Runtime_api_key_file.Not_an_owned_regular_file ->
    "could not be opened as a regular file by the user of the server: it is a link, a \
     folder, or a file this user cannot open"
  | Runtime_api_key_file.Missing -> "is missing"
  | Runtime_api_key_file.Not_private ->
    "must be owned by the user of the server, with no permission for its group or others"
  | Runtime_api_key_file.Empty -> "is empty"
  | Runtime_api_key_file.Control_character ->
    "holds a line break or another control character inside the secret"
  | Runtime_api_key_file.Json_document -> "holds a JSON document, not the secret alone"
;;

let disabled_reason_code = function
  | Not_configured -> "not_configured"
  | Secret_env_missing _ -> "secret_env_missing"
  | Secret_file_unreadable _ -> "secret_file_unreadable"
  | Client_id_empty -> "client_id_empty"
  | Client_secret_empty _ -> "client_secret_empty"
  | Redirect_uri_not_https -> "redirect_uri_not_https"
  | Redirect_uri_malformed -> "redirect_uri_malformed"
  | Redirect_uri_callback_mismatch _ -> "redirect_uri_callback_mismatch"
  | Redirect_uri_origin_mismatch _ -> "redirect_uri_origin_mismatch"
;;

let disabled_reason_detail = function
  | Not_configured -> "no OAuth login client block is configured in config.json"
  | Secret_env_missing { env_var } ->
    Printf.sprintf "client secret environment variable %s is unset" env_var
  | Secret_file_unreadable { path; error } ->
    Printf.sprintf "client secret file %s %s" path (secret_file_error_sentence error)
  | Client_id_empty -> "client_id in config.json is empty"
  | Client_secret_empty { env_var = Some env_var } ->
    Printf.sprintf "client secret environment variable %s is empty" env_var
  | Client_secret_empty { env_var = None } ->
    "client secret environment variable is empty"
  | Redirect_uri_not_https ->
    "redirect_uri must be an https:// URL with a host and no query or fragment"
  | Redirect_uri_malformed ->
    "redirect_uri is not a valid scheme, host, optional port, and path"
  | Redirect_uri_callback_mismatch { expected_path; actual_path } ->
    Printf.sprintf
      "redirect_uri path %S does not match the server callback path %s"
      actual_path
      expected_path
  | Redirect_uri_origin_mismatch { base_url_origin; redirect_origin } ->
    Printf.sprintf
      "redirect_uri origin %s does not match the origin %s of the base URL (%s)"
      redirect_origin
      base_url_origin
      Env_config_core.http_base_url_setting
;;

let disabled_reason_to_json reason =
  let extra =
    match reason with
    | Not_configured | Client_id_empty | Redirect_uri_not_https | Redirect_uri_malformed -> []
    | Secret_env_missing { env_var } -> [ "env_var", `String env_var ]
    | Secret_file_unreadable { path; error = _ } -> [ "path", `String path ]
    | Client_secret_empty { env_var = Some env_var } -> [ "env_var", `String env_var ]
    | Client_secret_empty { env_var = None } -> []
    | Redirect_uri_callback_mismatch { expected_path; actual_path } ->
      [ "expected_path", `String expected_path; "actual_path", `String actual_path ]
    | Redirect_uri_origin_mismatch { base_url_origin; redirect_origin } ->
      [ "base_url_origin", `String base_url_origin
      ; "redirect_origin", `String redirect_origin
      ; "base_url_setting", `String Env_config_core.http_base_url_toml_key
      ]
  in
  `Assoc
    ([ "code", `String (disabled_reason_code reason)
     ; "detail", `String (disabled_reason_detail reason)
     ]
     @ extra)
;;

let disabled_reason_of_environment_error ?env_var = function
  | Login_client.Secret_variable_unset env_var -> Secret_env_missing { env_var }
  | Login_client.Client_refused Login_client.Client_id_empty -> Client_id_empty
  | Login_client.Client_refused Login_client.Client_secret_empty ->
    Client_secret_empty { env_var }
  | Login_client.Client_refused Login_client.Redirect_uri_not_https -> Redirect_uri_not_https
;;

let disabled_reason_of_config_refusal ?env_var = function
  | Google_client_refused error -> Google, disabled_reason_of_environment_error ?env_var error
  | Github_client_refused error -> Github, disabled_reason_of_environment_error ?env_var error
  | Slack_client_refused error -> Slack, disabled_reason_of_environment_error ?env_var error
  | Client_secret_file_refused { provider; path; error } ->
    provider, Secret_file_unreadable { path; error }
  | Redirect_not_the_callback { provider; callback_path; redirect_path } ->
    ( provider
    , Redirect_uri_callback_mismatch
        { expected_path = callback_path; actual_path = redirect_path } )
  | Redirect_not_on_the_base_url { provider; base_url_origin; redirect_origin } ->
    provider, Redirect_uri_origin_mismatch { base_url_origin; redirect_origin }
  | Redirect_not_read { provider; redirect_uri = _ } -> provider, Redirect_uri_malformed
;;

let disabled_reason_of_refusal refusal = disabled_reason_of_config_refusal refusal

let refusal_to_string refusal =
  let _, reason = disabled_reason_of_refusal refusal in
  let code = disabled_reason_code reason in
  let detail =
    match refusal with
    | Google_client_refused error ->
      "the google login client of config.json is refused: "
      ^ Login_client.environment_error_to_string error
    | Github_client_refused error ->
      "the github login client of config.json is refused: "
      ^ Login_client.environment_error_to_string error
    | Slack_client_refused error ->
      "the slack client of config.json is refused: "
      ^ Login_client.environment_error_to_string error
    | Client_secret_file_refused { provider; path; error } ->
      Printf.sprintf
        "the %s login client of config.json is refused: the client_secret_file %s %s"
        (provider_name provider)
        path
        (secret_file_error_sentence error)
    | Redirect_not_the_callback { provider; callback_path; redirect_path } ->
      Printf.sprintf
        "the redirect_uri of the %s login client of config.json has the path %S; the callback of \
         this server is %s"
        (provider_name provider)
        redirect_path
        callback_path
    | Redirect_not_on_the_base_url { provider; base_url_origin; redirect_origin } ->
      Printf.sprintf
        "the redirect_uri of the %s login client of config.json is on %s; the base URL of this \
         server (%s) is on %s"
        (provider_name provider)
        redirect_origin
        Env_config_core.http_base_url_setting
        base_url_origin
    | Redirect_not_read { provider; redirect_uri = _ } ->
      Printf.sprintf
        "the redirect_uri of the %s login client of config.json was refused: %s"
        (provider_name provider)
        (disabled_reason_detail reason)
  in
  Printf.sprintf "[%s] %s" code detail
;;

type clients =
  { google : Login_routes.google_login option
  ; github : Login_client.t option
  ; slack : Slack_link_routes.slack option
  }

let callback_path_of = function
  | Google -> Server_login_http.google_callback_path
  | Github -> Server_login_http.github_callback_path
  | Slack -> Slack_link_routes.callback_path
;;

(* What the boot compares to decide that the provider
   sends the browser of a login back to this server.

   A redirect as the operator wrote it: the origin, read by the parser of
   {!Server_request_authority}, and the path, byte for byte. The provider is
   sent the text, the browser follows it, and the router of this server
   looks the path of a request up as its bytes ([Http_server_eio]), so the
   path is not read through [Uri.path]: that gives [/auth/github/callback]
   for [/%61uth/github/callback] (uri 4.4.0), a path this server answers 404
   on. *)
type written_redirect =
  { origin : Server_request_authority.serialized_origin
  ; origin_text : string
  ; path : string
  }

let scheme_separator = "://"

(* RFC 3986 section 3: [scheme ":" "//" authority path]. The scheme holds no
   [:] and the authority ends at the first [/]. Whether what stands before
   that [/] is a scheme, [://] and an authority is the parser's to say; it
   refuses a userinfo, a [?], a [#] and a port it cannot read. *)
let read_redirect written =
  match String.index_opt written ':' with
  | None -> Error `Malformed
  | Some scheme_end ->
    let length = String.length written in
    let authority_start = scheme_end + String.length scheme_separator in
    if authority_start > length
    then Error `Malformed
    else (
      let path_start =
        Option.value (String.index_from_opt written authority_start '/') ~default:length
      in
      let origin_text = String.sub written 0 path_start in
      Result.map
        (fun origin ->
          { origin; origin_text; path = String.sub written path_start (length - path_start) })
        (Server_request_authority.parse_serialized_origin origin_text))
;;

(* Refine a declined HTTPS redirect without replacing the transport check.
   A different scheme or a rejected path keeps the transport's reason. *)
let has_malformed_https_origin redirect_uri =
  match read_redirect redirect_uri with
  | Ok _ -> false
  | Error `Malformed ->
    (match Uri.of_string redirect_uri with
     | exception Failure _ -> false
     | uri ->
       (match Uri.scheme uri with
        | Some "https" -> true
        | Some _ | None -> false))
;;

let client_refusal provider (configured : Masc_domain.login_client) error =
  let client_refused error =
    match provider with
    | Google -> Google_client_refused error
    | Github -> Github_client_refused error
    | Slack -> Slack_client_refused error
  in
  match error with
  | Login_client.Client_refused Redirect_uri_not_https as error ->
    if has_malformed_https_origin configured.redirect_uri
    then Redirect_not_read { provider; redirect_uri = configured.redirect_uri }
    else client_refused error
  | (Login_client.Client_refused (Client_id_empty | Client_secret_empty)
    | Login_client.Secret_variable_unset _) as error -> client_refused error
;;

(* The secret comes from the environment of this process or from a file, as
   the member names it. A file is read here, at this call, by the check of
   every credential file. *)
let client ~getenv provider (configured : Masc_domain.login_client) =
  let client_id = configured.client_id in
  let redirect_uri = configured.redirect_uri in
  match configured.client_secret with
  | Masc_domain.Client_secret_env client_secret_env ->
    Login_client.of_environment ~getenv ~client_id ~redirect_uri ~client_secret_env
    |> Result.map_error (client_refusal provider configured)
  | Masc_domain.Client_secret_file path ->
    let* client_secret =
      Runtime_api_key_file.read_file path
      |> Result.map_error (fun error -> Client_secret_file_refused { provider; path; error })
    in
    Login_client.make ~client_id ~client_secret ~redirect_uri
    |> Result.map_error (function
      | Login_client.Client_secret_empty ->
        (* [read_file] refuses an empty file before this. Were it to pass
           one, the refusal still names the file, where the remedy is. *)
        Client_secret_file_refused { provider; path; error = Runtime_api_key_file.Empty }
      | (Login_client.Client_id_empty | Login_client.Redirect_uri_not_https) as error ->
        client_refusal provider configured (Login_client.Client_refused error))
;;

let redirect_of provider client =
  let redirect_uri = Login_client.redirect_uri client in
  Result.map_error
    (fun `Malformed -> Redirect_not_read { provider; redirect_uri })
    (read_redirect redirect_uri)
;;

(* The provider sends the browser back to the redirect, and this server
   answers a callback on one path. *)
let on_the_callback provider client =
  let callback_path = callback_path_of provider in
  let* redirect = redirect_of provider client in
  if String.equal redirect.path callback_path
  then Ok client
  else
    Error (Redirect_not_the_callback { provider; callback_path; redirect_path = redirect.path })
;;

let clients_of_config ~getenv (configured : Authz_boot_mode_read.login_clients) =
  let* google =
    match configured.google with
    | None -> Ok None
    | Some configured ->
      let* client = client ~getenv Google configured in
      let* client = on_the_callback Google client in
      Ok (Some { Login_routes.client; cache = Oidc_google_exchange.cache () })
  in
  let* github =
    match configured.github with
    | None -> Ok None
    | Some configured ->
      let* client = client ~getenv Github configured in
      Result.map Option.some (on_the_callback Github client)
  in
  let slack_client config =
    let* client = client ~getenv Slack config in
    on_the_callback Slack client
  in
  let rec app_clients acc = function
    | [] -> Ok (List.rev acc)
    | (app_id, config) :: rest ->
      let* client = slack_client config in
      app_clients ((app_id, client) :: acc) rest
  in
  let* shared =
    match configured.slack with
    | None -> Ok None
    | Some config -> Result.map Option.some (slack_client config)
  in
  let* apps = app_clients [] configured.slack_apps in
  let slack =
    match shared, apps with
    | None, [] -> None
    | Some _, _ | None, _ :: _ ->
      Some { Slack_link_routes.clients = { shared; apps }; cache = Oidc_slack_exchange.cache () }
  in
  Ok { google; github; slack }
;;

type redirect_check =
  | Compared_with_the_base_url
  | No_base_url

let on_the_base_url authority provider client =
  let* redirect = redirect_of provider client in
  if Server_request_authority.serialized_origin_matches_authority redirect.origin authority
  then Ok ()
  else
    Error
      (Redirect_not_on_the_base_url
         { provider
         ; base_url_origin =
             Printf.sprintf
               "%s://%s"
               (Server_request_authority.scheme_to_string
                  (Server_request_authority.scheme authority))
               (Server_request_authority.rendered authority)
         ; redirect_origin = redirect.origin_text
         })
;;

let redirects_on_the_server ~base_url { google; github; slack } =
  match base_url with
  | None -> Ok No_base_url
  | Some authority ->
    let* () =
      match google with
      | None -> Ok ()
      | Some { Login_routes.client; cache = _ } -> on_the_base_url authority Google client
    in
    let* () =
      match github with
      | None -> Ok ()
      | Some client -> on_the_base_url authority Github client
    in
    let* () =
      match slack with
      | None -> Ok ()
      | Some { Slack_link_routes.clients = { shared; apps }; cache = _ } ->
        let* () =
          match shared with
          | None -> Ok ()
          | Some client -> on_the_base_url authority Slack client
        in
        List.fold_left
          (fun result (_, client) ->
             let* () = result in
             on_the_base_url authority Slack client)
          (Ok ()) apps
    in
    Ok Compared_with_the_base_url
;;

let redirects_on_the_operator_base_url ~operator_base_url ~trust_policy clients =
  redirects_on_the_server
    ~base_url:
      (* [Server_bootstrap_http.make_http_config] keeps a base URL that is
         set, so the identity the policy projects is the operator's. *)
      (Option.map
         (fun (_ : string) -> Server_request_authority.projection_context trust_policy)
         operator_base_url)
    clients
;;

type boot_refusal =
  | Config_refused of Authz_boot_mode.refusal
  | Login_refused of refusal
  | Trust_policy_refused of Server_request_authority.trust_policy_error

let judge_boot ~base_path ~getenv ~operator_base_url ~bind_host ~bind_port =
  let* login_clients =
    Authz_boot_mode_read.read_login_clients ~base_path
    |> Result.map_error (fun refusal -> Config_refused refusal)
  in
  let* clients =
    clients_of_config ~getenv login_clients
    |> Result.map_error (fun refusal -> Login_refused refusal)
  in
  let* trust_policy =
    Server_request_authority.make_trust_policy
      ~bind_host
      ~bind_port
      ~https_port:None
      ~explicit_base_url:operator_base_url
    |> Result.map_error (fun error -> Trust_policy_refused error)
  in
  redirects_on_the_operator_base_url ~operator_base_url ~trust_policy clients
  |> Result.map (fun (_ : redirect_check) -> ())
  |> Result.map_error (fun refusal -> Login_refused refusal)
;;

type provider_preflight =
  | Enabled
  | Disabled of disabled_reason

type preflight =
  { google : provider_preflight
  ; github : provider_preflight
  }

let preflight_provider ~getenv ~base_url provider = function
  | None -> Disabled Not_configured
  | Some (configured : Masc_domain.login_client) ->
    (match client ~getenv provider configured with
     | Error refusal ->
       let env_var =
         match configured.client_secret with
         | Masc_domain.Client_secret_env variable -> Some variable
         | Masc_domain.Client_secret_file (_ : string) -> None
       in
       Disabled (snd (disabled_reason_of_config_refusal ?env_var refusal))
     | Ok built ->
       (match on_the_callback provider built with
        | Error refusal -> Disabled (snd (disabled_reason_of_refusal refusal))
        | Ok built ->
          (match base_url with
           | None -> Enabled
           | Some authority ->
             (match on_the_base_url authority provider built with
              | Ok () -> Enabled
              | Error refusal -> Disabled (snd (disabled_reason_of_refusal refusal))))))
;;

let preflight_of_config ~getenv ~base_url (configured : Authz_boot_mode_read.login_clients) =
  { google = preflight_provider ~getenv ~base_url Google configured.google
  ; github = preflight_provider ~getenv ~base_url Github configured.github
  }
;;

let provider_preflight_to_json = function
  | Enabled -> `Assoc [ "enabled", `Bool true ]
  | Disabled reason ->
    `Assoc [ "enabled", `Bool false; "reason", disabled_reason_to_json reason ]
;;

let preflight_to_json { google; github } =
  `Assoc
    [ "google", provider_preflight_to_json google
    ; "github", provider_preflight_to_json github
    ]
;;

let draw_bytes = 32

let routes ~clock ~zone ({ google; github; slack = _ } : clients) =
  { Login_routes.zone
  ; transactions = Oidc_login_transaction.create ()
  ; google
  ; github
  ; get = Server_login_http.get ~clock
  ; post = Server_login_http.post ~clock
  ; now = Ptime_clock.now
  ; draw = (fun () -> Random_id.hex ~bytes:draw_bytes)
  }
;;
