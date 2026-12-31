(** Dashboard actor attribution keeps endpoint authorization separate: a
    request without an admitted caller is anonymous, and only then may it name
    itself with a hint. *)

open Alcotest

let with_temp_base_path f =
  let path = Filename.temp_file "masc-dashboard-actor-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o700;
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree path)
    (fun () -> f path)

let request ?token ~actor () =
  let headers =
    ("x-masc-agent", actor)
    :: (match token with
        | None -> []
        | Some token -> [ ("authorization", "Bearer " ^ token) ])
  in
  Httpun.Request.create
    ~headers:(Httpun.Headers.of_list headers)
    `GET
    "/api/v1/status"

let resolve request = Server_auth.dashboard_actor_resolution_for_request request

let project request = Server_auth.dashboard_actor_for_request request

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"

let test_anonymous_public_read_preserves_hint () =
  let request = request ~actor:"public-reader" () in
  (match resolve request with
   | Server_auth.Anonymous_actor_hint (Some actor) ->
       check string "anonymous hint" "public-reader" actor
   | Server_auth.Anonymous_actor_hint None | Server_auth.Authenticated_actor _ ->
       fail "expected Anonymous_actor_hint");
  check (option string) "public projection" (Some "public-reader") (project request);
  check bool "no admitted caller has no standing" true
    (Server_auth.request_credential_standing () = Server_auth.No_credential)

let observer_request ?authorization ?internal_token () =
  let target = "/mcp?sse_kind=observer" in
  let headers =
    []
    |> (fun headers ->
         match authorization with
         | None -> headers
         | Some value -> ("authorization", value) :: headers)
    |> fun headers ->
    match internal_token with
    | None -> headers
    | Some value -> ("x-masc-internal-token", value) :: headers
  in
  Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) `GET target

let test_credential_source_precedence () =
  let internal_only = observer_request ~internal_token:" internal-token " () in
  check
    (option string)
    "internal token trimmed"
    (Some "internal-token")
    (Server_auth.auth_token_from_request internal_only);
  let blank_internal = observer_request ~internal_token:"   " () in
  check
    (option string)
    "blank internal is not parsed"
    None
    (Server_auth.auth_token_from_request blank_internal);
  check bool "blank internal remains explicit" true
    (Server_auth.request_carries_auth_credential blank_internal);
  let internal_after_malformed_authorization =
    observer_request
      ~authorization:"Basic malformed"
      ~internal_token:"internal-token"
      ()
  in
  check
    (option string)
    "supported internal header retains precedence fallback"
    (Some "internal-token")
    (Server_auth.auth_token_from_request internal_after_malformed_authorization)

let test_bearer_authorization_parsing () =
  let whitespace_bearer = observer_request ~authorization:"Bearer   " () in
  check (option string) "whitespace-only bearer is rejected" None
    (Server_auth.auth_token_from_request whitespace_bearer);
  check bool "whitespace-only bearer still counts as presented credential" true
    (Server_auth.request_carries_auth_credential whitespace_bearer);
  let empty_after_space = observer_request ~authorization:"Bearer " () in
  check (option string) "empty bearer after space is rejected" None
    (Server_auth.auth_token_from_request empty_after_space);
  check bool "empty bearer after space still counts as presented credential" true
    (Server_auth.request_carries_auth_credential empty_after_space);
  let bare_scheme = observer_request ~authorization:"Bearer" () in
  check (option string) "bare scheme without space is rejected" None
    (Server_auth.auth_token_from_request bare_scheme);
  let mixed_case_trimmed =
    observer_request ~authorization:"bEaReR   secret-token \t " ()
  in
  check (option string) "case-insensitive bearer trims surrounding whitespace"
    (Some "secret-token")
    (Server_auth.auth_token_from_request mixed_case_trimmed);
  let internal_after_blank_bearer =
    observer_request
      ~authorization:"Bearer   "
      ~internal_token:"internal-token"
      ()
  in
  check (option string) "blank bearer falls through to internal header"
    (Some "internal-token")
    (Server_auth.auth_token_from_request internal_after_blank_bearer);
  check (option string) "SSOT bearer_token rejects whitespace-only" None
    (Authz_credential_presentation.bearer_token "Bearer   ");
  check (option string) "SSOT bearer_token parses mixed-case trimmed token"
    (Some "secret-token")
    (Authz_credential_presentation.bearer_token "bEaReR  secret-token ")

let test_workspace_bound_read_preconditions () =
  with_temp_base_path @@ fun base_path ->
  Unix.mkdir (Filename.concat base_path ".masc") 0o700;
  let config = Masc.Workspace.default_config base_path in
  let base = Unix.realpath base_path in
  let root = Unix.realpath (Filename.concat base_path ".masc") in
  let fields = ["expected_base_path",[base];"expected_masc_root",[root]] in
  let read ?(meth=`GET) path fields =
    let target = Uri.with_query (Uri.of_string path) fields |> Uri.to_string in
    Server_auth.validate_read_workspace_precondition ~config
      (Httpun.Request.create meth target) in
  List.iter (fun path ->
    check bool "the same bound workspace admits each read shape" true
      (read path fields=Ok Server_auth.Workspace_read_matched);
    check bool "a foreign workspace cannot answer under the old identity" true
      (read path ["expected_base_path",[base ^ "/foreign"];"expected_masc_root",[root]]
       =Error Masc.Workspace.Workspace_precondition_failed))
    ["/graphql";"/api/v1/board";"/api/v1/runtime/config/raw"];
  List.iter (fun malformed ->
    check bool "partial, duplicate and empty workspace values are refused" true
      (read "/graphql" malformed
       =Error Masc.Workspace.Invalid_workspace_precondition))
    [["expected_base_path",[base]];
     ["expected_base_path",[base;base];"expected_masc_root",[root]];
     ["expected_base_path",[base];"expected_masc_root",[root;root]];
     ["expected_base_path",[""];"expected_masc_root",[root]]];
  check bool "unbound reads retain ordinary query semantics" true
    (read "/api/v1/board" ["hearth",["research & design"]]=Ok Server_auth.Workspace_read_unbound);
  check bool "HEAD uses the same workspace precondition" true
    (read ~meth:`HEAD "/api/v1/board" fields=Ok Server_auth.Workspace_read_matched);
  check bool "POST retains its operation-owned precondition" true
    (read ~meth:`POST "/api/v1/board" ["expected_base_path",[base]]=Ok Server_auth.Workspace_read_unbound)

let test_caller_cache_scope_key_varies_by_role_pat_and_narrowing () =
  let uid = Result.get_ok (Authz_types.User_id.of_string "user-alice") in
  let sid = Result.get_ok (Authz_types.Session_id.of_string "sess-1") in
  let pid = Result.get_ok (Authz_types.Pat_id.of_string "pat-1") in
  let psid = Result.get_ok (Authz_types.Permission_set_id.of_string "pset-1") in
  let mk ~binding ~pat_binding ~role ~narrowing : Masc.Auth_gate.authenticated =
    { Masc.Auth_gate.principal = Authz_types.Principal.Human uid
    ; binding
    ; pat_binding
    ; role
    ; narrowing
    }
  in
  let key caller = Server_auth_context.caller_cache_scope_key ~caller () in
  let admin_session =
    mk
      ~binding:(Masc.Auth_gate.Session sid)
      ~pat_binding:Authz_types.Pat_binding.Not_pat
      ~role:Masc_domain.Admin
      ~narrowing:Auth.Unnarrowed
  in
  let worker_session =
    mk
      ~binding:(Masc.Auth_gate.Session sid)
      ~pat_binding:Authz_types.Pat_binding.Not_pat
      ~role:Masc_domain.Worker
      ~narrowing:Auth.Unnarrowed
  in
  let narrowed_worker =
    mk
      ~binding:(Masc.Auth_gate.Session sid)
      ~pat_binding:Authz_types.Pat_binding.Not_pat
      ~role:Masc_domain.Worker
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = psid
           ; name = "readers"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list [ Masc_domain.CanReadState ]
           })
  in
  let pat_read_only =
    let scope : Authz_types.Authorization_scope.t =
      { Authz_types.Authorization_scope.all with
        allowed_effects =
          Authz_types.Effect_scope.only
            (Authz_types.Effect.Set.singleton Authz_types.Effect.Read_state)
      }
    in
    mk
      ~binding:(Masc.Auth_gate.Pat pid)
      ~pat_binding:(Authz_types.Pat_binding.Pat { scope; expires_at = None })
      ~role:Masc_domain.Worker
      ~narrowing:Auth.Unnarrowed
  in
  let pat_read_and_tool =
    let scope : Authz_types.Authorization_scope.t =
      { Authz_types.Authorization_scope.all with
        allowed_effects =
          Authz_types.Effect_scope.only
            (Authz_types.Effect.Set.of_list
               [ Authz_types.Effect.Read_state; Authz_types.Effect.Use_tool ])
      }
    in
    mk
      ~binding:(Masc.Auth_gate.Pat pid)
      ~pat_binding:(Authz_types.Pat_binding.Pat { scope; expires_at = None })
      ~role:Masc_domain.Worker
      ~narrowing:Auth.Unnarrowed
  in
  check bool "same user admin vs worker role produces distinct scope key" false
    (String.equal (key admin_session) (key worker_session));
  check bool "same user unnarrowed vs narrowed worker produces distinct scope key" false
    (String.equal (key worker_session) (key narrowed_worker));
  check bool "same user session vs PAT produces distinct scope key" false
    (String.equal (key worker_session) (key pat_read_only));
  check bool "same PAT id with different allowed_effects produces distinct scope key" false
    (String.equal (key pat_read_only) (key pat_read_and_tool));
  check bool "authz_head changes scope key for the same caller" false
    (String.equal
       (Server_auth_context.caller_cache_scope_key ~caller:admin_session ())
       (Server_auth_context.caller_cache_scope_key
          ~caller:admin_session
          ~authz_head:Authz_record.genesis
          ()))

let () =
  Eio_main.run @@ fun _env ->
  Server_request_authority.with_current
    (loopback_request_authority ())
    (fun () ->
       run "server_auth_dashboard_actor_resolution"
         [ ( "resolution"
           , [ test_case "workspace-bound reads preserve exact query authority" `Quick
                 test_workspace_bound_read_preconditions
             ; test_case "anonymous public hint is preserved" `Quick
                 test_anonymous_public_read_preserves_hint
             ; test_case "credential precedence" `Quick
                 test_credential_source_precedence
             ; test_case "bearer authorization parsing" `Quick
                 test_bearer_authorization_parsing
             ; test_case "caller_cache_scope_key varies by role, PAT scope, narrowing, and authz head" `Quick
                 test_caller_cache_scope_key_varies_by_role_pat_and_narrowing
             ] )
         ])
