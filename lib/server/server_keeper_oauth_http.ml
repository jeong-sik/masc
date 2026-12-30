(** See server_keeper_oauth_http.mli. *)

module Http = Http_server_eio

let escape value =
  let buffer = Buffer.create (String.length value) in
  String.iter
    (function
      | '&' -> Buffer.add_string buffer "&amp;"
      | '<' -> Buffer.add_string buffer "&lt;"
      | '>' -> Buffer.add_string buffer "&gt;"
      | '"' -> Buffer.add_string buffer "&quot;"
      | '\'' -> Buffer.add_string buffer "&#39;"
      | character -> Buffer.add_char buffer character)
    value;
  Buffer.contents buffer
;;

type completion_signal =
  { ok : bool
  ; keeper : string
  ; provider : string
  ; auto_close : bool
  }

(* Static script with no interpolated request data: reads HTML-escaped data-*
   attributes from #oauth-result so popup completion signals stay strictly
   same-origin and CSP-nonce-compliant without JS string injection. Auto-close
   is gated on data-auto-close="true" so warnings or tool-discovery failures
   stay visible to the operator while the opener still refreshes immediately. *)
let completion_script =
  {|(function(){var el=document.getElementById("oauth-result");if(!el)return;var payload={type:"masc:oauth-complete",ok:el.getAttribute("data-ok")==="true",keeper:el.getAttribute("data-keeper")||"",provider:el.getAttribute("data-provider")||""};try{if(window.opener&&typeof window.opener.postMessage==="function"){window.opener.postMessage(payload,window.location.origin);}}catch(_e){}if(payload.ok&&el.getAttribute("data-auto-close")==="true"&&window.opener){try{window.close();}catch(_e){}}})();|}
;;

let render_page ~nonce ?completion ~title ~heading ~detail () =
  let csp =
    match completion with
    | Some _ ->
      Printf.sprintf
        "default-src 'none'; script-src %s; style-src %s; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        (Csp_nonce.source nonce)
        (Csp_nonce.source nonce)
    | None ->
      Printf.sprintf
        "default-src 'none'; style-src %s; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        (Csp_nonce.source nonce)
  in
  let headers =
    ("referrer-policy", "no-referrer") :: Csp_nonce.html_headers ~policy:csp
  in
  let main_attrs, script_tag =
    match completion with
    | None -> "", ""
    | Some { ok; keeper; provider; auto_close } ->
      let attrs =
        Printf.sprintf
          {| id="oauth-result" data-ok="%s" data-auto-close="%s" data-keeper="%s" data-provider="%s"|}
          (if ok then "true" else "false")
          (if auto_close then "true" else "false")
          (escape keeper)
          (escape provider)
      in
      let script =
        Printf.sprintf "\n<script %s>%s</script>" (Csp_nonce.attribute nonce) completion_script
      in
      attrs, script
  in
  let body =
    Printf.sprintf
      {|<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>%s</title>
<style %s>
 :root { color-scheme: light dark; }
 body { font: 15px/1.6 ui-sans-serif, system-ui, sans-serif;
        margin: 0; min-height: 100vh; display: grid; place-items: center; }
 main { max-width: 34rem; padding: 2rem; }
 h1 { font-size: 1.25rem; margin: 0 0 .5rem; }
 p { margin: 0; opacity: .8; }
</style></head>
<body><main%s><h1>%s</h1><p>%s</p></main>%s</body></html>
|}
      (escape title)
      (Csp_nonce.attribute nonce)
      main_attrs
      (escape heading)
      (escape detail)
      script_tag
  in
  headers, body
;;

let respond_page ?status ?completion reqd ~title ~heading ~detail =
  let headers, body =
    render_page ~nonce:(Csp_nonce.draw ()) ?completion ~title ~heading ~detail ()
  in
  Http.Response.html ?status ~headers body reqd
;;

(* Who else uses the login, and who was to and does not. *)
let about_sharing = function
  | None -> []
  | Some { Server_keeper_oauth.users; not_added; stopped; without_tools } ->
    let names = String.concat ", " in
    let used =
      match users with
      | [] -> []
      | _ :: _ -> [ Printf.sprintf "%s also use%s this login."
                      (names users) (match users with [ _ ] -> "s" | _ -> "") ]
    in
    let missing =
      match not_added, stopped with
      | [], None -> []
      | [], Some reason -> [ Printf.sprintf "The change stopped early: %s." reason ]
      | _ :: _, _ ->
        [ Printf.sprintf "Not added: %s%s. Add them from the Keeper's settings; no new login is needed."
            (names not_added)
            (Option.fold ~none:"" ~some:(Printf.sprintf " (%s)") stopped)
        ]
    in
    let toolless =
      List.map
        (fun (keeper, reason) -> Printf.sprintf "%s got no tool list: %s." keeper reason)
        without_tools
    in
    used @ missing @ toolless
;;

let handle_callback ~clock request reqd =
  let single = Server_utils.single_query_param request in
  match Server_auth.current_server_state () with
  | None ->
    respond_page ~status:`Service_unavailable reqd ~title:"masc"
      ~heading:"This server is still starting"
      ~detail:"Start the login again once it is up."
  | Some state ->
    let config = Mcp_server.workspace_config state in
    (match single "error", single "code", single "state", single "iss" with
     (* RFC 6749 §3.1 & RFC 9207 §2 forbid duplicate OAuth callback parameters. *)
     | Error (`Duplicate _), _, _, _
     | _, Error (`Duplicate _), _, _
     | _, _, Error (`Duplicate _), _
     | _, _, _, Error (`Duplicate _) ->
       respond_page ~status:`Bad_request reqd ~title:"masc"
         ~heading:"This callback is malformed"
         ~detail:
           "The callback carried duplicate OAuth query parameters (RFC 6749 §3.1 / RFC 9207 §2). \
            Start the login again."
     (* The provider says the operator declined, or it refused the request.
        Its own words, because ours would be a guess at what happened on a
        screen we never saw. *)
     | Ok (Some provider_error), Ok _, Ok state_value, Ok iss ->
       let cimd_fell_back =
         match state_value with
         | Some state_value ->
           Server_keeper_oauth.reject_callback ~provider_error ?iss
             ~base_path:config.Workspace.base_path
             ~state:state_value ~now:(Time_compat.now ()) ()
         | None -> false
       in
       let base_detail =
         match single "error_description" with
         | Ok (Some description) -> description
         | Ok None | Error (`Duplicate _) -> provider_error
       in
       let detail =
         if cimd_fell_back then
           base_detail
           ^ " — This provider rejected MASC's public client metadata document; start the login again to automatically fall back to dynamic client registration."
         else base_detail
       in
       respond_page ~status:`Bad_request reqd ~title:"masc"
         ~heading:"The provider did not grant this"
         ~detail
     | Ok None, Ok (Some code), Ok (Some state_value), Ok iss
       when String.trim code <> "" && String.trim state_value <> "" ->
       (match
          Server_keeper_oauth.finish ?iss ~clock ~config
            ~state:state_value ~code ~now:(Unix.gettimeofday ()) ()
        with
        | Ok attached ->
          let shared = about_sharing attached.Server_keeper_oauth.shared in
          (* masc cannot tell which user signed in. A login that others use too
             may be another user's now, so the page stays to say who they are. *)
          let auto_close =
            Option.is_none attached.Server_keeper_oauth.warning
            && Result.is_ok attached.Server_keeper_oauth.tool_discovery
            && List.is_empty shared
          in
          respond_page reqd ~title:"masc"
            ~completion:
              { ok = true
              ; keeper = attached.Server_keeper_oauth.keeper
              ; provider = attached.Server_keeper_oauth.provider_id
              ; auto_close
              }
            ~heading:
              (let account = attached.Server_keeper_oauth.account in
               if Keeper_oauth_account.is_default account
               then
                 Printf.sprintf "%s is attached to %s" attached.Server_keeper_oauth.keeper
                   attached.Server_keeper_oauth.provider_label
               else
                 Printf.sprintf "%s is attached to %s as %s"
                   attached.Server_keeper_oauth.keeper
                   attached.Server_keeper_oauth.provider_label
                   (Keeper_oauth_account.to_string account))
            ~detail:
              (let outcome =
                 match attached.Server_keeper_oauth.tool_discovery with
                 (* Any account's tools: a turn offers every account's, and
                    a call names one when the Keeper holds several. *)
                 | Ok count ->
                   Printf.sprintf
                     "%d tools are now on that Keeper's surface. You can close this tab."
                     count
                 (* Attached, but the tool list did not come back. Saying so
                    beats a page that reads like success and a Keeper with no
                    new tools. *)
                 | Error problem ->
                   Printf.sprintf
                     "The credentials are stored, but asking what tools exist did \
                      not work: %s"
                     problem
               in
               (* Ahead of the outcome, because this is the page the operator
                  reads before closing the tab and what it says happens later
                  is the part they cannot come back to find. *)
               String.concat " "
                 (Option.to_list attached.Server_keeper_oauth.warning @ shared @ [ outcome ]))
        | Error message ->
          respond_page ~status:`Bad_request reqd ~title:"masc"
            ~heading:"That login could not be finished" ~detail:message)
     | Ok None, Ok _, Ok _, Ok _ ->
       respond_page ~status:`Bad_request reqd ~title:"masc"
         ~heading:"This is not a callback"
         ~detail:"A provider sends a code and the state it was given; this request carries neither.")
;;

(* What an operator can attach a Keeper to. Names and labels of files that
   ship with the binary, plus whether an operator app is on file for
   each -- nothing about any Keeper -- so it reads like the rest of the
   operator snapshot. *)
let handle_providers = (fun state req reqd ->
      let request_authority = Server_request_authority.current () in
      let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      (* Opens the app files of every declared provider. *)
      Http.Response.json_value_of_work ~compress:true ~request:req
        (Pool_work.io ~name:__FUNCTION__ (fun () ->
           ( `OK
           , `Assoc
               [ ( "providers"
                 , Server_keeper_oauth.declarations_json ?request_authority ~base_path () )
               ; "callback", Server_keeper_oauth.callback_json ?request_authority ()
               ] )))
        reqd)
;;

(* What each declared provider currently offers one Keeper. Names only --
   the same reason the secret projection reports names: a screen has no use
   for a credential and every use for knowing whether one is there. The
   services a Keeper is signed in to, and under which account names, are for
   its readers, and so is every other Keeper the answer names. *)
let handle_attached_tools = (fun state req reqd ->
      let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      match Server_utils.query_param req "keeper" with
      | None ->
        Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
          (`Assoc [ "error", `String "keeper is required" ])
          reqd
      | Some keeper ->
        Server_auth_gate_wrappers.with_keeper_access reqd
          ~scope:Server_auth_context.Private_read ~keeper (fun () ->
          let reads_keeper =
            match Server_auth_context.current () with
            | None -> fun (_ : string) -> false
            | Some { Server_auth_context.caller; state } ->
              fun keeper -> Server_auth_context.can_read_keeper_private ~state caller ~keeper
          in
          let request_authority = Server_request_authority.current () in
          Http.Response.json_value ~compress:true ~request:req
            (`Assoc
              [ "keeper", `String keeper
              ; ( "providers"
                , Server_keeper_oauth.attached_tools_json
                    ?request_authority ~base_path ~reads_keeper ~keeper () )
              ; "callback", Server_keeper_oauth.callback_json ?request_authority ()
              ])
            reqd))
;;

(* Recording an app an operator made themselves. Admin, because what it
   writes is what redeems a code: an id that is not theirs would send the
   consent somewhere else. Not scoped to a Keeper -- the client belongs to
   the install, the same as one this server registered. *)
let handle_attempt_status = (fun state _agent_name req reqd ->
      let field = Server_utils.query_param req in
      match field "keeper", field "provider", field "attempt_id" with
      | Some keeper, Some provider_id, Some attempt_id ->
        (match Server_keeper_oauth.account_named (field "account") with
         | Error message ->
           Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
             (`Assoc [ "error", `String message ])
             reqd
         | Ok account ->
           let json =
             Server_keeper_oauth.attempt_status_json
               ~base_path:(Mcp_server.workspace_config state).Workspace.base_path
               ~now:(Time_compat.now ()) ~keeper ~provider_id ~account ~attempt_id
           in
           Http.Response.json_value ~compress:true ~request:req json reqd)
      | _ ->
        Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
          (`Assoc [ "error", `String "keeper, provider and attempt_id are required" ])
          reqd)
;;

(* The same authority as starting a login, and for the same reason the
   login route gives: what this writes is what redeems a code. A stricter
   tier here refused the operator token the TUI carries, which is the one
   that is allowed to begin the flow this feeds. *)
let handle_set_client = (fun state _agent_name req reqd ->
      let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      Http.Request.read_body_async reqd (fun body_str ->
        let answer =
          match Yojson.Safe.from_string body_str with
          | exception Yojson.Json_error detail -> Error detail
          | `Assoc pairs ->
            let field key =
              match List.assoc_opt key pairs with
              | Some (`String value) -> Some value
              | Some _ | None -> None
            in
            (* Leaving the secret or the scopes out keeps what the app has on
               file, so a value that is there but not a string is refused
               rather than read as left out. *)
            let optional_field key =
              match List.assoc_opt key pairs with
              | None -> Ok None
              | Some (`String value) -> Ok (Some value)
              | Some (_ : Yojson.Safe.t) -> Error (Printf.sprintf "%s must be a string" key)
            in
            (match field "provider" with
             | None -> Error "provider is required"
             | Some provider_id ->
               (match field "client_id" with
                | None -> Error "client_id is required"
                | Some client_id ->
                  Result.bind (optional_field "client_secret") (fun client_secret ->
                    Result.bind (optional_field "scopes") (fun scopes ->
                      Result.bind (Server_keeper_oauth.account_in_body (`Assoc pairs))
                        (fun account ->
                          Server_keeper_oauth.set_client ~base_path ~provider_id ~account
                            ~client_id ~client_secret ~scopes)))))
          | _ -> Error "the request body is not an object"
        in
        match answer with
        | Error message ->
          Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
            (`Assoc [ "error", `String message ])
            reqd
        | Ok payload ->
          Http.Response.json_value ~compress:true ~request:req payload reqd))
;;

let json_object body_str =
  match Yojson.Safe.from_string body_str with
  | exception Yojson.Json_error detail -> Error detail
  | `Assoc _ as body -> Ok body
  | _ -> Error "the request body is not an object"
;;

let answer_json_object req reqd run =
  Http.Request.read_body_async reqd (fun body_str ->
    let answer = Result.bind (json_object body_str) run in
    match answer with
    | Error message ->
      Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
        (`Assoc [ "error", `String message ])
        reqd
    | Ok payload -> Http.Response.json_value ~compress:true ~request:req payload reqd)
;;

let string_field body key =
  match Json_util.assoc_member_opt key body with
  | Some (`String value) -> Some value
  | Some _ | None -> None
;;

(* Neither a yes nor a no is refused: read as "no", it would leave a token
   alive that the operator asked to have revoked. *)
let revoke_in_body body =
  Result.map (Option.value ~default:false) (Json_util.optional_bool body "revoke")
;;

(* Detaching one Keeper from one provider. The same authority as attaching
   one: it deletes a credential the login route wrote, and an operator token
   the TUI carries is the one allowed to begin that flow. Not scoped to the
   install -- the token belongs to the Keeper the request names. *)
let disconnect_request body_str =
  let open Result.Syntax in
  let* body = json_object body_str in
  let* () =
    match body with
    | `Assoc fields ->
        Json_decode_fields.object_members ~context:"OAuth disconnect"
          ~required:[ "keeper"; "provider" ] ~optional:[ "account"; "revoke" ] fields
    | _ -> Error "expected an OAuth disconnect request"
  in
  let* keeper = Json_decode_fields.required_string_field body "keeper" in
  let* provider_id = Json_decode_fields.required_string_field body "provider" in
  let* account = Server_keeper_oauth.account_in_body body in
  let* revoke =
    match Json_util.assoc_member_opt "revoke" body with
    | None -> Ok false
    | Some _ -> Json_decode_fields.required_bool_field body "revoke"
  in
  Ok (keeper, provider_id, account, revoke)
;;

let handle_disconnect ~clock state _agent_name req reqd =
  let config = Mcp_server.workspace_config state in
  Http.Request.read_body_async reqd (fun body_str ->
    let refused message =
      Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
        (`Assoc [ "error", `String message ]) reqd
    in
    match disconnect_request body_str with
    | Error message -> refused message
    | Ok (keeper, provider_id, account, revoke) ->
        match Server_keeper_oauth.disconnect ~clock ~config ~keeper ~provider_id ~account ~revoke
                ~now:(Time_compat.now ()) () with
        | Error (Keeper_identity_tools.Detach_refused message) -> refused message
        | Error (Keeper_identity_tools.Detach_unconfirmed reason) ->
            Log.Server.warn "OAuth detachment incomplete for %s/%s: %s" keeper provider_id reason;
            Http.Response.json_value ~status:`Internal_server_error ~compress:true ~request:req
              (`Assoc
                [ "error_code", `String "disconnect_unconfirmed"
                ; "error", `String "Detachment may be incomplete. Check the attached services before retrying."
                ]) reqd
        | Ok payload -> Http.Response.json_value ~compress:true ~request:req payload reqd)
;;

(* Whom a login can be given to. Admin, like giving it: the answer says which
   Keepers hold a login under this name. *)
let handle_share_choices state _agent_name req reqd =
  let field = Server_utils.query_param req in
  let answer =
    let open Result.Syntax in
    let* provider_id = Option.to_result (field "provider") ~none:"provider is required" in
    let* account = Server_keeper_oauth.account_named (field "account") in
    Server_keeper_login_sharing.choices ~config:(Mcp_server.workspace_config state) ~provider_id
      ~account
  in
  match answer with
  | Ok payload -> Http.Response.json_value ~compress:true ~request:req payload reqd
  | Error message ->
    Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
      (`Assoc [ "error", `String message ])
      reqd
;;

(* Giving a login that was made already to more Keepers. The same authority as
   making one; which Keepers may get it is asked for each of them. *)
let handle_share ~clock state _agent_name req reqd =
  let config = Mcp_server.workspace_config state in
  answer_json_object req reqd (fun body ->
    let open Result.Syntax in
    let* provider_id =
      Option.to_result (string_field body "provider") ~none:"provider is required"
    in
    let* account = Server_keeper_oauth.account_in_body body in
    let* keepers = Server_keeper_oauth.keepers_in_body body in
    let* source =
      match Json_util.assoc_member_opt "keeper" body with
      | None -> Ok Keeper_login_sharing.The_shared_login
      | Some (`String keeper) -> Ok (Keeper_login_sharing.The_login_of keeper)
      | Some _ -> Error "keeper must be a string"
    in
    Server_keeper_login_sharing.share ~clock ~config ~source ~provider_id ~account ~keepers
      ~now:(Time_compat.now ()) ())
;;

let handle_delete_login ~clock state _agent_name req reqd =
  let config = Mcp_server.workspace_config state in
  answer_json_object req reqd (fun body ->
    let open Result.Syntax in
    let* provider_id =
      Option.to_result (string_field body "provider") ~none:"provider is required"
    in
    let* account = Server_keeper_oauth.account_in_body body in
    let* revoke = revoke_in_body body in
    Server_keeper_login_sharing.delete ~clock ~config ~provider_id ~account ~revoke
      ~now:(Time_compat.now ()) ())
;;

(* The operator's report that the provider's own page refused masc's client
   document. That page never sends the browser back (RFC 6749 4.1.2.1), so
   the operator is the only witness. Admin, the same as starting the login it
   refers to: what it records decides which client the next login uses. *)
let handle_client_document_refused state _agent_name req reqd =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  Http.Request.read_body_async reqd (fun body_str ->
    let answer =
      match Yojson.Safe.from_string body_str with
      | exception Yojson.Json_error detail -> Error (`Bad_request, detail)
      | `Assoc pairs as body ->
        let field key =
          match List.assoc_opt key pairs with
          | Some (`String value) -> Some value
          | Some _ | None -> None
        in
        (match field "keeper", field "provider", field "attempt_id" with
         | Some keeper, Some provider_id, Some attempt_id ->
           (match Server_keeper_oauth.account_in_body body with
            | Error message -> Error (`Bad_request, message)
            | Ok account ->
              (match
                 Server_keeper_oauth.record_client_document_refused ~base_path
                   ~now:(Time_compat.now ()) ~keeper ~provider_id ~account ~attempt_id
               with
               | Ok () -> Ok ()
               | Error refusal ->
                 (* A well-formed report that does not match a waiting
                    document login conflicts with the login's state; a
                    record that could not be written is this server's. *)
                 let status =
                   match refusal with
                   | Server_keeper_oauth.No_login_awaiting
                   | Server_keeper_oauth.Not_the_client_document
                   | Server_keeper_oauth.No_registration_fallback -> `Conflict
                   | Server_keeper_oauth.Record_failed _ -> `Internal_server_error
                 in
                 Error (status, Server_keeper_oauth.client_document_refusal_message refusal)))
         | _ -> Error (`Bad_request, "keeper, provider and attempt_id are required"))
      | _ -> Error (`Bad_request, "the request body is not an object")
    in
    match answer with
    | Error (status, message) ->
      Http.Response.json_value ~status ~compress:true ~request:req
        (`Assoc [ "error", `String message ])
        reqd
    | Ok () ->
      Http.Response.json_value ~compress:true ~request:req
        (`Assoc [ "recorded", `Bool true ])
        reqd)
;;

let handle_google_drive_quota ~clock state _agent_name req reqd =
  let config = Mcp_server.workspace_config state in
  let field = Server_utils.query_param req in
  match field "keeper" with
  | None ->
    Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
      (`Assoc [ "error", `String "keeper is required" ])
      reqd
  | Some raw_keeper ->
    let keeper = String.trim raw_keeper in
    if String.equal keeper ""
    then
      Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
        (`Assoc [ "error", `String "keeper is required" ])
        reqd
    else
      (match Server_keeper_oauth.account_named (field "account") with
     | Error message ->
       Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
         (`Assoc [ "error", `String message ])
         reqd
     | Ok account ->
       let refresh =
         Option.bind (field "refresh") String_util.bool_of_word = Some true
       in
       let json =
         Server_keeper_oauth.google_drive_quota_json ~refresh ~clock ~config
           ~keeper ~account ~now:(Time_compat.now ()) ()
       in
       Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_client_metadata request reqd =
  match Server_keeper_oauth.client_metadata_json () with
  | Some document -> Http.Response.json_value ~request document reqd
  | None ->
    Http.Response.json_value ~status:`Not_found ~request
      (`Assoc [ "error", `String "No public OAuth client metadata configured" ]) reqd
;;

let add_routes ~clock router =
  router
  |> Server_route.get Server_route.Always_public (Server_keeper_oauth.client_metadata_path ()) handle_client_metadata
  |> Server_route.get (Server_route.Self_authenticated Route_access.External_oauth_callback) (Server_keeper_oauth.callback_path ()) (handle_callback ~clock)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/keepers/oauth/providers" handle_providers
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/keepers/oauth/attached-tools" handle_attached_tools
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/google-drive-quota" (handle_google_drive_quota ~clock)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/attempt-status" handle_attempt_status
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/client" handle_set_client
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/share-choices"
       handle_share_choices
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/share"
       (handle_share ~clock)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/logins/delete"
       (handle_delete_login ~clock)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/disconnect" (handle_disconnect ~clock)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/keepers/oauth/client-document-refused" handle_client_document_refused
;;

module For_testing = struct
  type nonrec completion_signal = completion_signal =
    { ok : bool
    ; keeper : string
    ; provider : string
    ; auto_close : bool
    }

  let render_page ?completion ~title ~heading ~detail () =
    render_page ~nonce:(Csp_nonce.draw ()) ?completion ~title ~heading ~detail ()
  ;;
end
