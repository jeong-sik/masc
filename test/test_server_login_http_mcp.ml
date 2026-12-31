open Authz_types
open Test_server_login_http_fixture

module Q = Authz_browser_request
module R = Login_routes

(* The text of a tool result, as the answer of the route it stands for. *)
let tool_text (reply : reply) =
  match at [ "result"; "content" ] reply with
  | `List [ `Assoc fields ] ->
    (match List.assoc_opt "text" fields with
     | Some (`String text) -> text
     | _ -> Alcotest.failf "no text in %S" reply.body)
  | _ -> Alcotest.failf "no content in %S" reply.body
;;

let call_whoami ?(arguments = `Assoc []) ~id () =
  rpc ~id "tools/call" ~params:(`Assoc [ "name", `String "masc_whoami"; "arguments", arguments ])
;;

let a_person_calls_mcp () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let issued =
      send
        admin
        router
        ~meth:"POST"
        ~path:"/api/v1/auth/pats"
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:
          {|{"name":"a test","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
    in
    let pat_id, token =
      match member "pat_id" issued, member "token" issued with
      | Some (`String pat_id), Some (`String token) -> pat_id, token
      | _ -> Alcotest.failf "no PAT in %S" issued.body
    in
    let bearer = [ "Authorization", "Bearer " ^ token ] in
    let as_pat ?(headers = []) body = mcp ~headers:(bearer @ headers) (fresh_browser ()) router body in
    (* Who may send a message at all. *)
    Alcotest.(check string)
      "no credential"
      ("401 " ^ Masc.Auth_gate.reason_to_string Masc.Auth_gate.Credential_required)
      (whoami_line (mcp (fresh_browser ()) router (rpc ~id:1 "tools/list")));
    let legacy = [ "Authorization", "Bearer " ^ String.make 64 'f' ] in
    Alcotest.(check string)
      "a credential the who-am-I route refuses is refused in its words"
      (whoami router (fresh_browser ()) ~headers:legacy ())
      (whoami_line (mcp ~headers:legacy (fresh_browser ()) router (rpc ~id:1 "tools/list")));
    (* The handshake of a client that starts with initialize. *)
    let initialized =
      as_pat
        (rpc
           ~id:1
           "initialize"
           ~params:
             (`Assoc
                 [ "protocolVersion", `String "2025-06-18"
                 ; "capabilities", `Assoc []
                 ; "clientInfo", `Assoc [ "name", `String "test"; "version", `String "0" ]
                 ]))
    in
    Alcotest.(check int) ("initialize: " ^ initialized.body) 200 initialized.status;
    Alcotest.(check string)
      "tools, whose list changes when the engine is ready"
      {|{"tools":{"listChanged":true}}|}
      (Yojson.Safe.to_string (at [ "result"; "capabilities" ] initialized));
    let startup_sid =
      match all "mcp-session-id" initialized with
      | [ sid ] -> sid
      | [] | _ :: _ :: _ ->
        Alcotest.failf "expected one startup mcp-session-id in %S" initialized.body
    in
    Fun.protect
      ~finally:(fun () -> Server_mcp_transport_http.forget_mcp_session startup_sid)
      (fun () ->
        Alcotest.(check bool)
          "startup initialize issues a valid session id"
          true
          (Mcp_session.is_valid startup_sid);
        Alcotest.(check (option string))
          "startup initialize binds session owner to the caller"
          (Some (Server_auth_context.actor_of_principal (Principal.Human (user_of t admin))))
          (Server_mcp_transport_http.session_owner startup_sid));
    let notified = as_pat {|{"jsonrpc":"2.0","method":"notifications/initialized"}|} in
    Alcotest.(check (pair int string)) "a notification" (202, "") (notified.status, notified.body);
    let called = as_pat (call_whoami ~id:3 ()) in
    Alcotest.(check int) ("tools/call: " ^ called.body) 200 called.status;
    Alcotest.(check string)
      "the tool acts as the person of the PAT"
      "200 admin human by pat"
      (whoami_line { status = 200; headers = []; body = tool_text called });
    Alcotest.(check string)
      "and the result is no error"
      "false"
      (Yojson.Safe.to_string (at [ "result"; "isError" ] called));
    let with_argument = as_pat (call_whoami ~id:4 ~arguments:(`Assoc [ "user", `String "someone" ]) ()) in
    Alcotest.(check (pair int string))
      ("an argument the tool does not take: " ^ with_argument.body)
      (200, "true")
      (with_argument.status, Yojson.Safe.to_string (at [ "result"; "isError" ] with_argument));
    Alcotest.(check int)
      "a tool the endpoint does not have"
      (wire Masc.Mcp_error_code.Invalid_params)
      (error_code (as_pat (rpc ~id:5 "tools/call" ~params:(`Assoc [ "name", `String "masc_keeper_up" ]))));
    let unknown = as_pat (rpc ~id:6 "resources/list") in
    Alcotest.(check (pair int int))
      "a method the endpoint does not have"
      (200, wire Masc.Mcp_error_code.Method_not_found)
      (unknown.status, error_code unknown);
    (* What is no message. *)
    List.iter
      (fun (label, body, code) ->
        let reply = as_pat body in
        Alcotest.(check (pair int int)) (label ^ ": " ^ reply.body) (400, wire code) (reply.status, error_code reply))
      [ "text that is not JSON", "{", Masc.Mcp_error_code.Parse_error
      ; "a batch", "[]", Masc.Mcp_error_code.Invalid_request
      ];
    let only_json =
      send
        (fresh_browser ())
        router
        ~meth:"POST"
        ~path:Server_person_mcp.path
        ~headers:([ "Content-Type", "application/json"; "Accept", "application/json" ] @ bearer)
        ~body:(rpc ~id:7 "tools/list")
    in
    Alcotest.(check (pair int int))
      ("an Accept without the event stream: " ^ only_json.body)
      (400, wire Masc.Mcp_error_code.Invalid_request)
      (only_json.status, error_code only_json);
    Alcotest.(check int)
      "a message over the bound"
      413
      (as_pat (String.make (Server_person_mcp.max_message_bytes + 1) ' ')).status;
    Alcotest.(check int)
      "the endpoint opens no stream"
      405
      (send (fresh_browser ()) router ~meth:"GET" ~path:Server_person_mcp.path ~headers:bearer).status;
    (* A revision that selects its protocol on every request. *)
    let revision = Mcp_transport_protocol.protocol_version_2026_07_28 in
    let stateless ?(revision = revision) ~id () =
      rpc
        ~id
        "tools/call"
        ~params:
          (`Assoc
              [ "name", `String "masc_whoami"
              ; ( "_meta"
                , `Assoc
                    [ Mcp_transport_protocol.protocol_version_meta_key, `String revision
                    ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc []
                    ] )
              ])
    in
    let routing ?(revision = revision) method_ =
      [ "MCP-Protocol-Version", revision; "Mcp-Method", method_; "Mcp-Name", "masc_whoami" ]
    in
    let per_request = as_pat ~headers:(routing "tools/call") (stateless ~id:8 ()) in
    Alcotest.(check int) ("a per-request revision: " ^ per_request.body) 200 per_request.status;
    Alcotest.(check (list string)) "names the revision back" [ revision ] (all "mcp-protocol-version" per_request);
    Alcotest.(check (list string)) "a per-request revision issues no session id" [] (all "mcp-session-id" per_request);
    Alcotest.(check string)
      "and calls the tool"
      "200 admin human by pat"
      (whoami_line { status = 200; headers = []; body = tool_text per_request });
    let mismatched = as_pat ~headers:(routing "tools/list") (stateless ~id:9 ()) in
    Alcotest.(check (pair int int))
      ("a routing header that is not the method of the body: " ^ mismatched.body)
      (400, wire Masc.Mcp_error_code.Header_mismatch)
      (mismatched.status, error_code mismatched);
    let unsupported =
      as_pat
        ~headers:(routing ~revision:"1999-01-01" "tools/call")
        (stateless ~revision:"1999-01-01" ~id:10 ())
    in
    Alcotest.(check (pair int int))
      ("a revision the server does not have: " ^ unsupported.body)
      (400, wire Masc.Mcp_error_code.Unsupported_protocol_version)
      (unsupported.status, error_code unsupported);
    (* A browser session. *)
    let by_session = mcp ~headers:(changing ~csrf ()) admin router (call_whoami ~id:11 ()) in
    Alcotest.(check int) ("a session with the token: " ^ by_session.body) 200 by_session.status;
    Alcotest.(check string)
      "acts as the person of the session"
      "200 admin human by session"
      (whoami_line { status = 200; headers = []; body = tool_text by_session });
    Alcotest.(check string)
      "a session without the CSRF token"
      ("403 " ^ Masc.Auth_gate.reason_to_string (Masc.Auth_gate.Session_refused Q.Csrf_missing))
      (whoami_line (mcp ~headers:(changing ()) admin router (call_whoami ~id:12 ())));
    (* The PAT, once revoked. *)
    let revoked =
      send admin router ~meth:"DELETE" ~path:("/api/v1/auth/pats/" ^ pat_id) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("revoked: " ^ revoked.body) 204 revoked.status;
    let ended = as_pat (rpc ~id:13 "tools/list") in
    Alcotest.(check string)
      "the revoked PAT sends no message"
      ("401 " ^ Masc.Auth_gate.reason_to_string (Masc.Auth_gate.Pat_refused Authz_pat.Ended))
      (whoami_line ended);
    Alcotest.(check (list string)) "its client reads what the server takes" [ "Bearer" ] (all "www-authenticate" ended))
;;

(* The Runtime and Keeper tools of the MCP endpoint (plan S1b-1b, S1b-1c). Each tool
   is the route of the person's page under another name: the same judgment,
   the same function, the same words. A PAT whose scope lacks the effect of
   the route is refused by the tool, and a Keeper of another person is one
   that is not there. *)
let call_tool ?(arguments = `Assoc []) ~id name =
  rpc ~id "tools/call" ~params:(`Assoc [ "name", `String name; "arguments", arguments ])
;;

let error_json text = Yojson.Safe.to_string (`Assoc [ "error", `String text ])

(* A PAT of [browser]'s person whose scope allows [effects]. *)
let person_pat router browser ~csrf effects =
  let issued =
    send
      browser
      router
      ~meth:"POST"
      ~path:"/api/v1/auth/pats"
      ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
      ~body:
        (Printf.sprintf
           {|{"name":"a test","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":%s},"expires_at_ms":null}|}
           effects)
  in
  match member "token" issued with
  | Some (`String token) -> token
  | _ -> Alcotest.failf "no PAT in %S" issued.body
;;

(* Whether the result of the tool [name] is an error, and its text. *)
let tool_answer router ?arguments token name =
  let reply =
    mcp ~headers:[ "Authorization", "Bearer " ^ token ] (fresh_browser ()) router (call_tool ?arguments ~id:1 name)
  in
  Alcotest.(check int) (name ^ ": " ^ reply.body) 200 reply.status;
  Yojson.Safe.to_string (at [ "result"; "isError" ] reply), tool_text reply
;;

(* The refusal of a route of a Keeper's turn or conversation, which names its
   case (issue #51747). *)
let route_error ~code text =
  Yojson.Safe.to_string (`Assoc [ "error", `String text; "code", `String code ])
;;

let a_person_keeps_keepers_over_mcp () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let user_id = user_of t admin in
    let account = get_ok (Provider_account_id.of_string "account-1") in
    (match
       Authz_provider_account.link
         t.routes.R.zone
         ~user_id
         ~provider_account_id:account
         ~integration_id:(get_ok (Integration_id.of_string "claude_code"))
     with
     | Ok () -> ()
     | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
    (match
       Authz_runtime.make
         t.routes.R.zone
         ~user_id
         ~provider_account_id:account
         ~runtime_id:(get_ok (Runtime_id.of_string "account-1.claude-sonnet-5-5"))
         ~asked:(asks_for "claude-sonnet-5-5")
         ~self_effects:Effect.(Set.of_list [ Invoke_model; Use_tool ])
         ~draw:(fun () -> "grant-1")
     with
     | Ok (_ : Grant_id.t) -> ()
     | Error error -> Alcotest.fail (Authz_write.error_detail error));
    (* Plan L2b: the tool reads the runtime.toml of the workspace and account
       records of the log, as the route does. *)
    declare_providers t;
    let connected = String.make 64 'e' in
    connect t ~user_id ~login_id:connected ~integration:"claude_code" [ "claude-sonnet-5" ];
    let pat = person_pat router in
    let reader = pat admin ~csrf {|["read_state"]|} in
    let owner = pat admin ~csrf {|["manage_own_keeper","manage_own_provider","read_state"]|} in
    let result = tool_answer router in
    let check label expected actual = Alcotest.(check (pair string string)) label expected actual in
    let keeper name = `Assoc [ "keeper_id", `String name ] in
    check
      "a PAT without the Keeper effect lists no Keeper"
      ("true", error_json (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_keeper))
      (result reader "masc_my_keepers");
    check
      "and makes none"
      ("true", error_json (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_keeper))
      (result reader "masc_my_keeper_create" ~arguments:(keeper "keeper-1"));
    check
      "a PAT without the provider effect lists no Runtime"
      ("true", error_json (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_provider))
      (result reader "masc_my_runtimes");
    check
      "the Runtimes of the person"
      ( "false"
      , Printf.sprintf
          {|{"provider_accounts":[{"provider_account_id":"account-1","kind":"login","integration_id":"claude_code"},{"provider_account_id":"%s","kind":"login","integration_id":"claude_code"}],"runtimes":[{"runtime_id":"account-1.claude-sonnet-5-5","provider_account_id":"account-1","model":"claude-sonnet-5-5","effort":null,"thinking":null,"unread":null},{"runtime_id":"%s.claude-sonnet-5","provider_account_id":"%s","model":"claude-sonnet-5","effort":null,"thinking":null,"unread":null}]}|}
          connected
          connected
          connected )
      (result owner "masc_my_runtimes");
    check "no Keeper yet" ("false", {|{"keepers":[]}|}) (result owner "masc_my_keepers");
    Alcotest.(check string)
      "a Keeper without a name is refused by the definition of the tool"
      "true"
      (fst (result owner "masc_my_keeper_create"));
    check
      "a name that is not a Keeper name, in the words of the route"
      ( "true"
      , error_json
          "keeper_name must match [A-Za-z0-9._-]+ and must not be a reserved path component (. or ..)" )
      (result owner "masc_my_keeper_create" ~arguments:(keeper ".."));
    check
      "a Keeper"
      ("false", {|{"keeper_id":"keeper-1","record":"made","definition":"written"}|})
      (result owner "masc_my_keeper_create" ~arguments:(keeper "keeper-1"));
    check
      "the same Keeper again"
      ("false", {|{"keeper_id":"keeper-1","record":"existing","definition":"existing"}|})
      (result owner "masc_my_keeper_create" ~arguments:(keeper "keeper-1"));
    (* The definition is the file the engine starts the Keeper from. *)
    let definition_path ?(owner_id = user_id) name =
      let keeper_id = get_ok (Keeper_id.of_string name) in
      let keepers =
        match Authz_zone.read t.routes.R.zone with
        | Error uncertain -> Alcotest.fail (Authz_zone.uncertain_to_string uncertain)
        | Ok trusted ->
          Authz_keeper.owned (trusted :> Authz_zone.snapshot).Authz_zone.state owner_id
      in
      let engine_name =
        match List.assoc_opt keeper_id keepers with
        | Some keeper -> Engine_name.to_string keeper.Authz_keeper_state.engine_name
        | None -> Alcotest.failf "the person owns no Keeper %s" name
      in
      Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:t.base engine_name
    in
    let defined ?owner_id name =
      match Masc.Keeper_types_profile_toml.inspect_keeper_toml (definition_path ?owner_id name) with
      | Error error ->
        Alcotest.fail (Masc.Keeper_types_profile_toml.keeper_toml_load_error_to_string error)
      | Ok (_, defaults) -> defaults
    in
    let mode name =
      Option.map
        Masc.Keeper_activation_mode.to_string
        (defined name).Masc.Keeper_types_profile.activation_mode
    in
    Alcotest.(check (option string)) "waits to be woken" (Some "on_demand") (mode "keeper-1");
    let chosen ?(name = "keeper-chosen") mode =
      `Assoc
        [ "keeper_id", `String name
        ; "instructions", `String "Answer in one line."
        ; "activation_mode", `String mode
        ]
    in
    check
      "a Keeper with instructions and a mode"
      ("false", {|{"keeper_id":"keeper-chosen","record":"made","definition":"written"}|})
      (result owner "masc_my_keeper_create" ~arguments:(chosen "autonomous"));
    Alcotest.(check (option string)) "takes turns of its own" (Some "autonomous") (mode "keeper-chosen");
    Alcotest.(check (option string))
      "is told what its owner wrote"
      (Some "주인이 지은 너의 이름은 `keeper-chosen` 다.\n\nAnswer in one line.")
      (defined "keeper-chosen").Masc.Keeper_types_profile.instructions;
    check
      "another mode for a Keeper that is defined"
      ( "true"
      , error_json
          "You made this Keeper before, and its instructions or its activation mode differ. Nothing was changed. Use another name for a Keeper with these." )
      (result owner "masc_my_keeper_create" ~arguments:(chosen "on_demand"));
    Alcotest.(check (option string)) "changes nothing" (Some "autonomous") (mode "keeper-chosen");
    Alcotest.(check string)
      "a mode that is not the owner's to choose"
      "true"
      (fst (result owner "masc_my_keeper_create" ~arguments:(chosen ~name:"keeper-manual" "manual")));
    check
      "blank instructions"
      ("true", error_json "The instructions are blank. Leave them out for the default ones.")
      (result
         owner
         "masc_my_keeper_create"
         ~arguments:(`Assoc [ "keeper_id", `String "keeper-blank"; "instructions", `String " " ]));
    (* Text the engine would refuse is refused before the log record: the list
       of the person's Keepers below has none of the refused names. *)
    check
      "instructions the engine refuses"
      ( "true"
      , error_json
          "The instructions are refused: keeper.instructions contains OPERATOR_TODO placeholder text." )
      (result
         owner
         "masc_my_keeper_create"
         ~arguments:
           (`Assoc
               [ "keeper_id", `String "keeper-todo"; "instructions", `String "OPERATOR_TODO" ]));
    let of_length n = `Assoc [ "keeper_id", `String "keeper-long"; "instructions", `String (String.make n 'a') ] in
    check
      "instructions over the limit"
      ("true", error_json "The instructions are longer than 12288 bytes.")
      (result owner "masc_my_keeper_create" ~arguments:(of_length 12289));
    (* A definition the engine cannot read is not reported as written. *)
    let chosen_path = definition_path "keeper-chosen" in
    let written = In_channel.with_open_bin chosen_path In_channel.input_all in
    let put text = Out_channel.with_open_bin chosen_path (fun oc -> output_string oc text) in
    put "[keeper";
    check
      "a definition the server cannot read"
      ( "true"
      , error_json
          "The Keeper is recorded, but the server could not confirm the definition it starts the Keeper from. Make it again with the same name. If that fails too, ask the operator of this server." )
      (result owner "masc_my_keeper_create" ~arguments:(chosen "autonomous"));
    put written;
    (* A request that stopped after the log record leaves no definition. *)
    Sys.remove (definition_path "keeper-chosen");
    check
      "a Keeper without a definition gets one"
      ("false", {|{"keeper_id":"keeper-chosen","record":"existing","definition":"written"}|})
      (result owner "masc_my_keeper_create" ~arguments:(chosen "autonomous"));
    check
      "a Runtime no one made"
      ("true", error_json "No model of yours has this id.")
      (result
         owner
         "masc_my_keeper_assign"
         ~arguments:(`Assoc [ "keeper_id", `String "keeper-1"; "runtime_id", `String "account-2.claude-sonnet-5-5" ]));
    check
      "its owner's Runtime, with the arguments in the other order"
      ("false", {|{"keeper_id":"keeper-1","runtime_id":"account-1.claude-sonnet-5-5","record":"assigned"}|})
      (result
         owner
         "masc_my_keeper_assign"
         ~arguments:(`Assoc [ "runtime_id", `String "account-1.claude-sonnet-5-5"; "keeper_id", `String "keeper-1" ]));
    let readers value = `Assoc [ "keeper_id", `String "keeper-1"; "readers", `String value ] in
    check
      "its owner puts the Keeper in the shared pool"
      ("false", {|{"keeper_id":"keeper-1","readers":"shared_pool","record":"set"}|})
      (result owner "masc_my_keeper_readers" ~arguments:(readers "shared_pool"));
    check
      "and takes it out"
      ("false", {|{"keeper_id":"keeper-1","readers":"owner_only","record":"set"}|})
      (result owner "masc_my_keeper_readers" ~arguments:(readers "owner_only"));
    (* The route of the person's page calls the same function. *)
    let over_the_page value =
      let reply =
        send
          admin
          router
          ~meth:"POST"
          ~path:Masc.Auth_preview_keeper.readers_path
          ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
          ~body:(Yojson.Safe.to_string (readers value))
      in
      reply.status, reply.body
    in
    Alcotest.(check (pair int string))
      "the page of the person puts it in the pool"
      (200, {|{"keeper_id":"keeper-1","readers":"shared_pool","record":"set"}|})
      (over_the_page "shared_pool");
    Alcotest.(check (pair int string))
      "and takes it out over the page"
      (200, {|{"keeper_id":"keeper-1","readers":"owner_only","record":"set"}|})
      (over_the_page "owner_only");
    let listed =
      listed_keepers
        t
        (user_of t admin)
        [ "keeper-1", Some "account-1.claude-sonnet-5-5"; "keeper-chosen", None ]
    in
    check "the Keeper on its Runtime" ("false", listed) (result owner "masc_my_keepers");
    Alcotest.(check string)
      "the page of the person lists the same"
      listed
      (send admin router ~meth:"GET" ~path:Masc.Auth_preview_keeper.keepers_path).body;
    (* Another person. *)
    let (_ : string) = registration_of (register t admin ~csrf {|{"provider":"github","user_id":7}|}) in
    let other = fresh_browser () in
    Alcotest.(check int) "another person joins" 200 (sign_in t other ~user_id:7).status;
    let theirs = pat other ~csrf:(csrf_of t other) {|["manage_own_keeper","read_state"]|} in
    check "who owns no Keeper" ("false", {|{"keepers":[]}|}) (result theirs "masc_my_keepers");
    let give_the_first_runtime =
      `Assoc [ "keeper_id", `String "keeper-1"; "runtime_id", `String "account-1.claude-sonnet-5-5" ]
    in
    check
      "and gives the first person's Keeper no Runtime"
      ("true", error_json "No Keeper of yours has this name.")
      (result theirs "masc_my_keeper_assign" ~arguments:give_the_first_runtime);
    check
      "nor puts it in the shared pool"
      ("true", error_json "No Keeper of yours has this name.")
      (result theirs "masc_my_keeper_readers" ~arguments:(readers "shared_pool"));
    (* The same creation request is a conflict for the first person and
       a new Keeper for the second (issue #51073). *)
    let original = (defined "keeper-1").Masc.Keeper_types_profile.instructions in
    let instructions = "  첫 줄\n다음 줄  " in
    let custom = `Assoc [ "keeper_id", `String "keeper-1"; "instructions", `String instructions ] in
    let make browser =
      send browser router ~meth:"POST" ~path:Masc.Auth_preview_keeper.keepers_path
        ~headers:(("Content-Type", "application/json") :: changing ~csrf:(csrf_of t browser) ())
        ~body:(Yojson.Safe.to_string custom)
    in
    Alcotest.(check int) "creation cannot change an existing definition" 409 (make admin).status;
    check
      "another owner can use the same name with their own instructions"
      ("false", {|{"keeper_id":"keeper-1","record":"made","definition":"written"}|})
      (result theirs "masc_my_keeper_create" ~arguments:custom);
    Alcotest.(check int) "the same choice over HTTP is idempotent" 200 (make other).status;
    Alcotest.(check (option string))
      "the new Keeper keeps the person's lines and spaces"
      (Some ("주인이 지은 너의 이름은 `keeper-1` 다.\n\n" ^ instructions))
      (defined ~owner_id:(user_of t other) "keeper-1").Masc.Keeper_types_profile.instructions;
    Alcotest.(check (option string))
      "the first person's instructions stay unchanged"
      original
      (defined "keeper-1").Masc.Keeper_types_profile.instructions;
    check
      "which is theirs, with no Runtime"
      ("false", listed_keepers t (user_of t other) [ "keeper-1", None ])
      (result theirs "masc_my_keepers");
    check
      "a Runtime of the first person is not theirs to give it"
      ("true", error_json "No model of yours has this id.")
      (result theirs "masc_my_keeper_assign" ~arguments:give_the_first_runtime);
    check "the first person's Keeper is as it was" ("false", listed) (result owner "masc_my_keepers");
    (* Plan S1b-1c: one turn of a Keeper. The tool stops where the route
       stops, before any client starts. *)
    let turn name message = `Assoc [ "keeper_id", `String name; "message", `String message ] in
    check
      "a PAT without the Keeper effect asks no Keeper"
      ("true", error_json (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_keeper))
      (result reader "masc_my_keeper_turn" ~arguments:(turn "keeper-1" "hello"));
    check
      "a turn of a Keeper no one made"
      ("true", route_error ~code:"unknown_keeper" "No Keeper of yours has this name.")
      (result owner "masc_my_keeper_turn" ~arguments:(turn "keeper-2" "hello"));
    check
      "a turn of their Keeper of that name does not run on the first person's Runtime"
      ( "true"
      , route_error ~code:"keeper_has_no_runtime" "The Keeper has no model. Give it one of yours first."
      )
      (result theirs "masc_my_keeper_turn" ~arguments:(turn "keeper-1" "hello"));
    check
      "a blank message, in the words of the route"
      ("true", route_error ~code:"message_blank" "The message is blank.")
      (result owner "masc_my_keeper_turn" ~arguments:(turn "keeper-1" " "));
    Alcotest.(check string)
      "a turn without a message is refused by the definition of the tool"
      "true"
      (fst (result owner "masc_my_keeper_turn" ~arguments:(keeper "keeper-1")));
    (* Plan S1b-3: a new conversation of a Keeper. The tool stops where the
       route stops. *)
    check
      "a PAT without the Keeper effect starts no conversation"
      ("true", error_json (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_keeper))
      (result reader "masc_my_keeper_conversation_new" ~arguments:(keeper "keeper-1"));
    check
      "a conversation of a Keeper no one made"
      ("true", route_error ~code:"unknown_keeper" "No Keeper of yours has this name.")
      (result owner "masc_my_keeper_conversation_new" ~arguments:(keeper "keeper-2"));
    check
      "a conversation of their Keeper of that name does not start on the first person's account"
      ( "true"
      , route_error ~code:"keeper_has_no_runtime" "The Keeper has no model. Give it one of yours first."
      )
      (result theirs "masc_my_keeper_conversation_new" ~arguments:(keeper "keeper-1"));
    Alcotest.(check string)
      "a conversation without a Keeper is refused by the definition of the tool"
      "true"
      (fst (result owner "masc_my_keeper_conversation_new"));
    (* The read of a conversation. A token reads it with the Keeper effect
       and [read_state] together. The endpoint of the tools asks [read_state]
       of every message, so the token that lacks it is tried on the route. *)
    check
      "a PAT without the Keeper effect reads no conversation"
      ("true", error_json (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_keeper))
      (result reader "masc_my_keeper_conversation" ~arguments:(keeper "keeper-1"));
    let keepers_only = pat admin ~csrf {|["manage_own_keeper"]|} in
    let by_route token path =
      (send (fresh_browser ()) router ~meth:"GET" ~path ~headers:[ "Authorization", "Bearer " ^ token ]).status
    in
    Alcotest.(check int)
      "a PAT that manages Keepers lists them on the route"
      200
      (by_route keepers_only Masc.Auth_preview_keeper.keepers_path);
    Alcotest.(check int)
      "and reads no conversation, as it reads no state"
      403
      (by_route keepers_only (Masc.Auth_preview_keeper.conversation_path ^ "?keeper_id=keeper-1"));
    Alcotest.(check int)
      "the PAT with both reads it on the route"
      200
      (by_route owner (Masc.Auth_preview_keeper.conversation_path ^ "?keeper_id=keeper-1"));
    (* A deletion is judged as a turn is: a token that reads state alone
       deletes nothing, and one that manages Keepers is told when no
       conversation of the person has the id. *)
    let delete_by_route token id =
      let reply =
        send
          (fresh_browser ())
          router
          ~meth:"DELETE"
          ~path:(Masc.Auth_preview_keeper.conversation_entry_prefix ^ id)
          ~headers:[ "Authorization", "Bearer " ^ token ]
      in
      reply.status, reply.body
    in
    Alcotest.(check int)
      "a PAT that reads state deletes no conversation"
      403
      (fst (delete_by_route reader "conversation-1"));
    Alcotest.(check (pair int string))
      "a PAT that manages Keepers is told no conversation of the person has the id"
      (404, route_error ~code:"unknown_conversation" "No conversation of yours has this id.")
      (delete_by_route owner "conversation-1");
    (* The tool of a deletion stops where the route stops. *)
    let conversation id = `Assoc [ "conversation_id", `String id ] in
    check
      "a PAT without the Keeper effect deletes no conversation by the tool"
      ("true", error_json (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Pat_scope_lacks_own_keeper))
      (result reader "masc_my_keeper_conversation_delete" ~arguments:(conversation "conversation-1"));
    check
      "the tool is told no conversation of the person has the id"
      ("true", route_error ~code:"unknown_conversation" "No conversation of yours has this id.")
      (result owner "masc_my_keeper_conversation_delete" ~arguments:(conversation "conversation-1"));
    Alcotest.(check string)
      "a deletion without a conversation is refused by the definition of the tool"
      "true"
      (fst (result owner "masc_my_keeper_conversation_delete"));
    check
      "a Keeper with no turn yet has no conversation"
      ( "false"
      , {|{"keeper_id":"keeper-1","current_conversation_id":null,"conversations":[],"conversation_id":null,"turns":[]}|}
      )
      (result owner "masc_my_keeper_conversation" ~arguments:(keeper "keeper-1"));
    check
      "the conversation of a Keeper no one made"
      ("true", route_error ~code:"unknown_keeper" "No Keeper of yours has this name.")
      (result owner "masc_my_keeper_conversation" ~arguments:(keeper "keeper-2"));
    check
      "a conversation the Keeper does not have"
      ("true", route_error ~code:"unknown_conversation" "No conversation of this Keeper has this id.")
      (result
         owner
         "masc_my_keeper_conversation"
         ~arguments:(`Assoc [ "keeper_id", `String "keeper-1"; "conversation_id", `String "none" ]));
    check
      "an argument the definition of the tool does not have, before the route reads any"
      ( "true"
      , "Tool 'masc_my_keeper_conversation' received unsupported field(s): limit; accepted: keeper_id, \
         conversation_id" )
      (result
         owner
         "masc_my_keeper_conversation"
         ~arguments:(`Assoc [ "keeper_id", `String "keeper-1"; "limit", `String "1" ]));
    check
      "their Keeper of that name has no conversation of the first person's"
      ( "false"
      , {|{"keeper_id":"keeper-1","current_conversation_id":null,"conversations":[],"conversation_id":null,"turns":[]}|}
      )
      (result theirs "masc_my_keeper_conversation" ~arguments:(keeper "keeper-1")))
;;

(* The folder of the Keeper definitions, which a server makes when it starts.
   Without it no Keeper is known to be missing. *)
let make_keepers_folder t = Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path:t.base)

(* The patch that a save answers with. *)
let saved_patch (flag, text) =
  Alcotest.(check string) ("a save: " ^ text) "false" flag;
  Yojson.Safe.Util.member "patch" (Yojson.Safe.from_string text)
;;

(* An operator can inspect panel instructions in the dashboard and over MCP.
   The same person's PAT can list ordinary patches but cannot read a panel. *)
let panel_patches_require_an_operator_session () =
  with_installation (fun t ->
    make_keepers_folder t;
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int) "the Admin joins" 200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let reader = person_pat router admin ~csrf {|["read_state"]|} in
    let writer = person_pat router admin ~csrf {|["read_state","use_tool"]|} in
    let (_ : string) = registration_of (register t admin ~csrf {|{"provider":"github","user_id":7}|}) in
    let other = fresh_browser () in
    Alcotest.(check int) "another person joins" 200 (sign_in t other ~user_id:7).status;
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
    let store id text =
      Fs_compat.save_file (Patchbay_toml.patch_file_path ~config_root ~id) text
    in
    (* A single model with no outside cables still holds private instructions. *)
    store "panel" {|[patch]
name = "Private review"
operator_authority = true
enabled = false
[[utilities]]
id = "question"
kind = "panel_input"
preset = "review"
[[utilities]]
id = "read"
kind = "model"
preset = "review"
instructions = "Private review criteria"
[[utilities]]
id = "answer"
kind = "panel_output"
preset = "review"
[[cables]]
id = "ask"
from = "utility:question.out.fire"
to = "utility:read.in.trigger"
[[cables]]
id = "reply"
from = "utility:read.out.fire"
to = "utility:answer.in.trigger"
|};
    store "ordinary" {|[patch]
name = "Without models"
operator_authority = true
enabled = false
|};
    let tool = "masc_my_patches" in
    let listed (flag, text) =
      let module U = Yojson.Safe.Util in
      Alcotest.(check string) "list succeeded" "false" flag;
      let json = Yojson.Safe.from_string text in
      Alcotest.(check int)
        "both files parsed" 0 (List.length (U.to_list (U.member "refused_patches" json)));
      U.to_list (U.member "patches" json)
      |> List.map (fun patch -> U.to_string (U.member "patch_id" patch))
      |> List.sort String.compare
    in
    let as_session browser =
      let csrf = csrf_of t browser in
      let reply = mcp ~headers:(changing ~csrf ()) browser router (call_tool ~id:1 tool) in
      listed (Yojson.Safe.to_string (at [ "result"; "isError" ] reply), tool_text reply)
    in
    let check = Alcotest.(check (list string)) in
    check "the operator session sees both patches" [ "ordinary"; "panel" ] (as_session admin);
    check "another person sees only the ordinary patch" [ "ordinary" ] (as_session other);
    check "read scope alone does not expose a panel" [ "ordinary" ]
      (listed (tool_answer router reader tool));
    check "write scope does not expose a panel either" [ "ordinary" ]
      (listed (tool_answer router writer tool)))
;;

(* The patch tools of the MCP endpoint (RFC
   a-persons-patch-reaches-their-own-keepers 2.5): a person's new patch is
   theirs, another person reads it and neither changes nor deletes it, and a
   PAT writes only with [use_tool] in its scope. *)
let a_person_keeps_patches_over_mcp () =
  with_installation (fun t ->
    make_keepers_folder t;
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let pat = person_pat router in
    let result = tool_answer router in
    let check label expected actual = Alcotest.(check (pair string string)) label expected actual in
    let reader = pat admin ~csrf {|["read_state"]|} in
    let writer = pat admin ~csrf {|["read_state","use_tool"]|} in
    let (_ : string) = registration_of (register t admin ~csrf {|{"provider":"github","user_id":7}|}) in
    let other = fresh_browser () in
    Alcotest.(check int) "another person joins" 200 (sign_in t other ~user_id:7).status;
    let theirs = pat other ~csrf:(csrf_of t other) {|["read_state","use_tool"]|} in
    let toml =
      "[patch]\nname = \"Mine\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n\n\
       [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\nexclude_actor = false\n"
    in
    let mine = `Assoc [ "patch_id", `String "mine" ] in
    let save ?(create_only = `Bool false) token =
      result
        token
        "masc_my_patch_save"
        ~arguments:(`Assoc [ "patch_id", `String "mine"; "toml", `String toml; "create_only", create_only ])
    in
    (* The patch [mine] as the person of [token] reads it: whose it is, and
       whether they may save it back. *)
    let as_read token =
      match result token "masc_my_patches" with
      | "false", text ->
        let module U = Yojson.Safe.Util in
        let json = Yojson.Safe.from_string text in
        (match
           List.filter
             (fun patch -> Yojson.Safe.equal (U.member "patch_id" patch) (`String "mine"))
             (U.to_list (U.member "patches" json))
         with
         | [] -> "none"
         | [ patch ] ->
           Yojson.Safe.to_string
             (`Assoc
                 (List.map
                    (fun name -> name, U.member name patch)
                    [ "authority"; "owner"; "mine"; "editable" ]))
         | _ :: _ :: _ -> Alcotest.failf "two patches named mine in %S" text)
      | flag, text -> Alcotest.failf "masc_my_patches answered %s %S" flag text
    in
    let owned ~mine ~editable =
      Printf.sprintf
        {|{"authority":"owned","owner":"%s","mine":%b,"editable":%b}|}
        (User_id.to_string (user_of t admin))
        mine
        editable
    in
    check
      "no patch is stored"
      ("false", {|{"patches":[],"refused_patches":[]}|})
      (result reader "masc_my_patches");
    check
      "a PAT without use_tool saves none"
      ( "true"
      , error_json
          (Masc.Auth_gate.reason_to_string
             (Masc.Auth_gate.Pat_scope_lacks
                { permission = Masc_domain.CanBroadcast; effect_ = Effect.Use_tool })) )
      (save reader);
    Alcotest.(check string)
      "the person saves a patch, and the answer names the cable to a Keeper that has no definition"
      {|[{"cable_id":"c1","to":"keeper:alpha.in.inbox","reason":"keeper_absent"}]|}
      (Yojson.Safe.to_string (Yojson.Safe.Util.member "undelivered_cables" (saved_patch (save writer))));
    Alcotest.(check string)
      "it is theirs"
      (owned ~mine:true ~editable:true)
      (as_read writer);
    Alcotest.(check string)
      "read without use_tool, it is neither mine nor editable"
      (owned ~mine:false ~editable:false)
      (as_read reader);
    Alcotest.(check string)
      "another person reads it as the first person's"
      (owned ~mine:false ~editable:false)
      (as_read theirs);
    check
      "and does not save over it"
      ("true", error_json (Patchbay_toml.auth_error_to_string (Patchbay_toml.Owned_by_another "mine")))
      (save theirs);
    check
      "nor delete it"
      ("true", error_json (Patchbay_toml.auth_error_to_string (Patchbay_toml.Owned_by_another "mine")))
      (result theirs "masc_my_patch_delete" ~arguments:mine);
    check
      "a save of a new patch is refused when the id is taken"
      ("true", error_json "patch 'mine' is already stored")
      (save writer ~create_only:(`Bool true));
    Alcotest.(check string)
      "create_only is a boolean"
      "true"
      (fst (save writer ~create_only:(`String "true")));
    let delete revision =
      result writer "masc_my_patch_delete"
        ~arguments:(`Assoc [ "patch_id", `String "mine"; "expected_revision", revision ])
    in
    let revision = Yojson.Safe.Util.member "revision" (saved_patch (save writer)) in
    Alcotest.(check string) "a different revision is refused" "true"
      (fst (delete (`String (String.make 64 '0'))));
    Alcotest.(check string) "the saved file survives the conflict"
      (owned ~mine:true ~editable:true) (as_read writer);
    check "the person deletes the version they read"
      ("false", {|{"patch_id":"mine"}|}) (delete revision);
    Alcotest.(check string) "and it is gone" "none" (as_read writer);
    check
      "a deletion of a patch that is not stored"
      ("true", error_json "patch 'mine' is not stored")
      (result writer "masc_my_patch_delete" ~arguments:mine);
    let module Rows = Masc_test_deps.Audit_rows in
    let deletions =
      Rows.read (Masc.Workspace.default_config t.base)
      |> List.filter (Rows.has_action Masc.Audit_log.(Patch Delete_patch))
      |> List.map (fun (row : Rows.row) ->
        ( row.agent_id
        , match row.outcome with
          | Masc.Audit_log.Success -> "done"
          | Masc.Audit_log.Deferred -> "deferred"
          | Masc.Audit_log.Failure reason -> reason ))
    in
    let account browser = User_id.to_string (user_of t browser) in
    Alcotest.(check (list (pair string string)))
      "the audit rows name who asked for each deletion, and what became of it"
      [ account other, "not_allowed"
      ; account admin, "changed_since_read"
      ; account admin, "done"
      ; account admin, "not_stored"
      ]
      deletions)
;;

(* Makes a Keeper for the person of [token], who has none, and gives its
   engine name. *)
let make_the_keeper router token =
  Alcotest.(check string)
    "a Keeper is made"
    "false"
    (fst (tool_answer router token "masc_my_keeper_create" ~arguments:(`Assoc [ "keeper_id", `String "helper" ])));
  let module U = Yojson.Safe.Util in
  match U.to_list (U.member "keepers" (Yojson.Safe.from_string (snd (tool_answer router token "masc_my_keepers")))) with
  | [ keeper ] -> U.to_string (U.member "engine_name" keeper)
  | keepers -> Alcotest.failf "%d Keepers" (List.length keepers)
;;

(* A cable into a Keeper's inbox delivers when the patch reaches that Keeper
   and the server has its definition. The others are saved too, and the save
   and the list name them, each with the reason the passage record gives. *)
let a_patch_names_its_cables_that_deliver_nothing () =
  with_installation (fun t ->
    make_keepers_folder t;
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let effects = {|["manage_own_keeper","read_state","use_tool"]|} in
    let mine = person_pat router admin ~csrf effects in
    let (_ : string) = registration_of (register t admin ~csrf {|{"provider":"github","user_id":7}|}) in
    let other = fresh_browser () in
    Alcotest.(check int) "another person joins" 200 (sign_in t other ~user_id:7).status;
    let theirs = person_pat router other ~csrf:(csrf_of t other) effects in
    let result = tool_answer router in
    let module U = Yojson.Safe.Util in
    let rows name token tool = U.to_list (U.member name (Yojson.Safe.from_string (snd (result token tool)))) in
    let my_keeper = make_the_keeper router mine in
    let their_keeper = make_the_keeper router theirs in
    let cable (id, keeper) =
      Printf.sprintf
        "\n[[cables]]\nid = \"%s\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"keeper:%s.in.inbox\"\n"
        id
        keeper
    in
    let toml =
      "[patch]\nname = \"Three cables\"\n"
      ^ String.concat "" (List.map cable [ "mine", my_keeper; "theirs", their_keeper; "nobodys", "alpha" ])
    in
    let undelivered patch = Yojson.Safe.to_string (U.member "undelivered_cables" patch) in
    let named cables =
      Yojson.Safe.to_string
        (`List
            (List.map
               (fun (id, keeper, reason) ->
                  `Assoc
                    [ "cable_id", `String id
                    ; "to", `String (Printf.sprintf "keeper:%s.in.inbox" keeper)
                    ; "reason", `String reason
                    ])
               cables))
    in
    Alcotest.(check string)
      "another person's Keeper and one nobody made, and not my own"
      (named [ "theirs", their_keeper, "owner_mismatch"; "nobodys", "alpha", "keeper_absent" ])
      (undelivered
         (saved_patch
            (result
               mine
               "masc_my_patch_save"
               ~arguments:(`Assoc [ "patch_id", `String "three"; "toml", `String toml ]))));
    (* A Keeper made before the server wrote definitions has none. *)
    Sys.remove (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:t.base my_keeper);
    Alcotest.(check (list string))
      "while my Keeper has no definition, the list names all three"
      [ named
          [ "mine", my_keeper, "keeper_absent"
          ; "theirs", their_keeper, "owner_mismatch"
          ; "nobodys", "alpha", "keeper_absent"
          ]
      ]
      (List.map undelivered (rows "patches" mine "masc_my_patches")))
;;

(* Two sessions read the same patch and each saves its own change. The second
   save names the revision both read, which the first has replaced. *)
let a_save_replaces_only_the_revision_it_read () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let pat = person_pat router admin ~csrf:(csrf_of t admin) {|["read_state","use_tool"]|} in
    let result ?arguments name = tool_answer router ?arguments pat name in
    let module U = Yojson.Safe.Util in
    let field name patch = U.to_string (U.member name patch) in
    let save ?(naming = []) name =
      result
        "masc_my_patch_save"
        ~arguments:
          (`Assoc
              ([ "patch_id", `String "shared-draft"
               ; "toml", `String (Printf.sprintf "[patch]\nname = \"%s\"\n" name)
               ]
               @ naming))
    in
    let read_at revision = [ "expected_revision", `String revision ] in
    let stored () =
      match U.to_list (U.member "patches" (Yojson.Safe.from_string (snd (result "masc_my_patches")))) with
      | [ patch ] -> patch
      | patches -> Alcotest.failf "%d patches" (List.length patches)
    in
    let refused label (flag, (_ : string)) = Alcotest.(check string) label "true" flag in
    let first = field "revision" (saved_patch (save "First")) in
    let listed = stored () in
    Alcotest.(check string) "the list gives the revision the save answered" first (field "revision" listed);
    Alcotest.(check string)
      "which is the SHA-256 of the document it gives"
      Digestif.SHA256.(to_hex (digest_string (field "toml" listed)))
      first;
    let second = field "revision" (saved_patch (save "Second" ~naming:(read_at first))) in
    refused "the other session's save names a revision that is gone" (save "Third" ~naming:(read_at first));
    Alcotest.(check string) "and leaves the patch as it was" "Second" (field "name" (stored ()));
    Alcotest.(check string)
      "read again, it saves"
      "Third"
      (field "name" (saved_patch (save "Third" ~naming:(read_at second))));
    refused
      "a patch that was never saved has no revision"
      (save "Fourth" ~naming:(("create_only", `Bool true) :: read_at second));
    let third = field "revision" (stored ()) in
    Alcotest.(check string)
      "the patch is deleted"
      "false"
      (fst (result "masc_my_patch_delete" ~arguments:(`Assoc [ "patch_id", `String "shared-draft" ])));
    refused "a save over it does not bring it back" (save "Fourth" ~naming:(read_at third)))
;;

(* What [masc_my_patch_jacks] answers the PAT [token]. *)
let jack_answer router token ?module_ () =
  let arguments = Option.map (fun address -> `Assoc [ "module", `String address ]) module_ in
  tool_answer router ?arguments token "masc_my_patch_jacks"
;;

let jacks_read router token ?module_ () =
  match jack_answer router token ?module_ () with
  | "false", text -> Yojson.Safe.from_string text
  | flag, text -> Alcotest.failf "masc_my_patch_jacks answered %s %S" flag text
;;

let strings_of name json =
  List.map Yojson.Safe.Util.to_string (Yojson.Safe.Util.to_list (Yojson.Safe.Util.member name json))
;;

(* The one group of modules in [answer] that [address] is in. *)
let group_of answer address =
  match
    List.filter
      (fun group -> List.exists (String.equal address) (strings_of "addresses" group))
      Yojson.Safe.Util.(to_list (member "modules" answer))
  with
  | [ group ] -> group
  | groups -> Alcotest.failf "%s is in %d groups" address (List.length groups)
;;

let module_not_offered address =
  error_json
    (Printf.sprintf
       "the server offers you no module '%s'. masc_my_patch_jacks without module lists the modules it \
        offers you, and what it could not read."
       address)
;;

(* The jack list of the MCP endpoint (RFC
   a-persons-patch-reaches-their-own-keepers 2.5). Without a module it names
   the modules in groups that have the same ports, each port once, the tools
   by name, and the files the server does not read; with a module, the jacks
   of that module alone. *)
let a_person_reads_the_jacks_over_mcp () =
  with_installation (fun t ->
    let groups = Filename.concat (Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base) "groups" in
    Fs_compat.mkdir_p groups;
    let write_group id text = Fs_compat.save_file (Filename.concat groups (id ^ ".toml")) text in
    let readable = "[group]\nname = \"Review\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n" in
    write_group "review" readable;
    write_group "broken" "[group\n";
    make_keepers_folder t;
    Fs_compat.save_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:t.base "alpha") "[keeper]\n";
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let reader = person_pat router admin ~csrf:(csrf_of t admin) {|["read_state"]|} in
    let module U = Yojson.Safe.Util in
    let module F = Patchbay_first_class in
    let answer = jack_answer router reader in
    let jacks = jacks_read router reader in
    let texts key name json = List.map (fun row -> U.to_string (U.member key row)) (U.to_list (U.member name json)) in
    (* The row of the list [name] of [json] for the jack [value], as JSON
       text, or "none". *)
    let row name value json =
      match
        List.filter
          (fun row -> Yojson.Safe.equal (U.member "jack" row) (`String value))
          (U.to_list (U.member name json))
      with
      | [] -> "none"
      | [ row ] -> Yojson.Safe.to_string row
      | _ :: _ :: _ -> Alcotest.failf "two rows of %s are %s" name value
    in
    let every = jacks () in
    (* The answer about the module [address] as the ports of its group make
       it: a jack is the address, a dot and the port. *)
    let made_of_ports address =
      let rows ports ~into ~key =
        ( into
        , `List
            (List.map
               (function
                 | `Assoc ((_, `String port) :: facts) -> `Assoc ((key, `String (address ^ "." ^ port)) :: facts)
                 | row -> Alcotest.failf "%s names no port" (Yojson.Safe.to_string row))
               (U.to_list (U.member ports (group_of every address)))) )
      in
      Yojson.Safe.to_string
        (`Assoc
            [ rows "out_ports" ~into:"out_jacks" ~key:"jack"
            ; rows "in_ports" ~into:"in_jacks" ~key:"jack"
            ; rows "in_port_forms" ~into:"in_jack_forms" ~key:"form"
            ])
    in
    let addresses = List.concat_map (strings_of "addresses") (U.to_list (U.member "modules" every)) in
    Alcotest.(check (list string))
      "the modules of the workspace"
      [ "domain:tasks"; "domain:goals"; "domain:verifier"; "domain:board"; "keeper:alpha"; "group:review" ]
      addresses;
    List.iter
      (fun address ->
         Alcotest.(check string)
           (address ^ " has the jacks the ports of its group make")
           (Yojson.Safe.to_string (jacks ~module_:address ()))
           (made_of_ports address))
      addresses;
    Alcotest.(check (list string))
      "a Keeper's jacks, with whose patch may name each"
      [ {|{"jack":"keeper:alpha.out.turn_closed","produced":true,"operator_only":false,"own_keeper_only":false}|}
      ; {|{"jack":"keeper:alpha.out.connector_message","produced":true,"operator_only":false,"own_keeper_only":true}|}
      ; {|{"jack":"keeper:alpha.out.owner_mention","produced":true,"operator_only":true,"own_keeper_only":false}|}
      ; {|{"jack":"keeper:alpha.out.connector_answer","produced":true,"operator_only":false,"own_keeper_only":true}|}
      ; {|{"jack":"keeper:alpha.out.tool_input","produced":true,"operator_only":true,"own_keeper_only":false}|}
      ; {|{"jack":"keeper:alpha.in.inbox","operator_only":false,"own_keeper_only":false}|}
      ; {|{"jack":"keeper:alpha.in.connector_turn","operator_only":false,"own_keeper_only":true}|}
      ; {|{"jack":"keeper:alpha.in.connector_reply","operator_only":false,"own_keeper_only":true}|}
      ; {|{"jack":"keeper:alpha.in.tool_run","operator_only":true,"own_keeper_only":false}|}
      ]
      (let alpha = jacks ~module_:"keeper:alpha" () in
       [ row "out_jacks" "keeper:alpha.out.turn_closed" alpha
       ; row "out_jacks" "keeper:alpha.out.connector_message" alpha
       ; row "out_jacks" "keeper:alpha.out.owner_mention" alpha
       ; row "out_jacks" "keeper:alpha.out.connector_answer" alpha
       ; row "out_jacks" "keeper:alpha.out.tool_input" alpha
       ; row "in_jacks" "keeper:alpha.in.inbox" alpha
       ; row "in_jacks" "keeper:alpha.in.connector_turn" alpha
       ; row "in_jacks" "keeper:alpha.in.connector_reply" alpha
       ; row "in_jacks" "keeper:alpha.in.tool_run" alpha
       ]);
    let group = jacks ~module_:"group:review" () in
    Alcotest.(check (list string))
      "a group's in jacks"
      [ "group:review.in.dispatch_one"; "group:review.in.route_owner"; "group:review.in.broadcast" ]
      (texts "jack" "in_jacks" group);
    Alcotest.(check (list string))
      "and its quorum, as a form"
      [ "group:review.in.quorum:<k>" ]
      (texts "form" "in_jack_forms" group);
    let tool =
      match strings_of "tools" every with
      | name :: (_ : string list) -> name
      | [] -> Alcotest.failf "no tool listed in %S" (Yojson.Safe.to_string every)
    in
    let one_tool = jacks ~module_:("tool:" ^ tool) () in
    Alcotest.(check (list string))
      "a tool has its four out jacks"
      (List.map
         (fun port -> F.out_jack_to_string { F.owner = F.Mod_tool tool; port })
         [ F.Out_tool_called; F.Out_tool_succeeded; F.Out_tool_failed; F.Out_all ])
      (texts "jack" "out_jacks" one_tool);
    Alcotest.(check (pair (list string) (list string)))
      "and no in jack"
      ([], [])
      (texts "jack" "in_jacks" one_tool, texts "form" "in_jack_forms" one_tool);
    Alcotest.(check (list string))
      "every store was read, the group file that does not read is named, and no add-on file is"
      [ "[]"; {|[{"group":"broken","reason":"invalid_toml"}]|}; "[]" ]
      (List.map
         (fun name -> Yojson.Safe.to_string (U.member name every))
         [ "unread_stores"; "refused_groups"; "refused_addons" ]);
    let malformed = "nowhere:at-all" in
    Alcotest.(check (pair string string))
      "an address the grammar refuses"
      ( "true"
      , error_json
          (match F.parse_module_addr malformed with
           | Error reason -> reason
           | Ok (_ : F.module_addr) -> Alcotest.failf "%s parses" malformed) )
      (answer ~module_:malformed ());
    List.iter
      (fun (label, address) ->
         Alcotest.(check (pair string string)) label ("true", module_not_offered address) (answer ~module_:address ()))
      [ "a group the workspace does not declare", "group:nobody"
      ; "a group whose file does not read", "group:broken"
      ];
    let size json = String.length (Yojson.Safe.to_string json) in
    let more = List.init 20 (Printf.sprintf "more-%d") in
    List.iter (fun id -> write_group id readable) more;
    Alcotest.(check int)
      "twenty more groups add their addresses, and no port"
      (List.fold_left (fun bytes id -> bytes + String.length (Printf.sprintf {|,"group:%s"|} id)) 0 more)
      (size (jacks ()) - size every))
;;

(* The jack list names each Goal, with the finished ones apart, each
   sub-board, and the schedules that send to the Patchbay and that the caller
   may read. A store the server cannot read is named, not shown as empty. *)
let the_jack_list_names_goals_sub_boards_and_schedules () =
  with_installation (fun t ->
    let access =
      Runtime_account_access.Multi_account
        { zone = t.routes.R.zone
        ; base_path = t.base
        ; now = (fun () -> Ptime.to_float_s (t.routes.R.now ()))
        }
    in
    Runtime_account_access.For_testing.with_published access (fun () ->
      let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
        ~observer_cursor:no_observer_position t.router in
      let admin = fresh_browser () in
      Alcotest.(check int)
        "the Admin joins"
        200
        (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
      let csrf = csrf_of t admin in
      let effects = {|["manage_own_keeper","read_state"]|} in
      let mine = person_pat router admin ~csrf effects in
      let (_ : string) = registration_of (register t admin ~csrf {|{"provider":"github","user_id":7}|}) in
      let other = fresh_browser () in
      Alcotest.(check int) "another person joins" 200 (sign_in t other ~user_id:7).status;
      let theirs = person_pat router other ~csrf:(csrf_of t other) effects in
      let config = Masc.Workspace.default_config t.base in
      let goal goal_id =
        match
          Goal_store.upsert_goal_with_events
            config
            ~actor:(Goal_event_row.Person "test")
            ~id:goal_id
            ~title:goal_id
            ~measure:(Goal_measure.done_when ~condition:(get_ok (Goal_measure.make_label "the work is done")))
            ~procedure:"read the work"
            ()
        with
        | Ok _ -> ()
        | Error error -> Alcotest.fail (Goal_store.write_error_to_string error)
      in
      goal "goal-open";
      goal "goal-done";
      (match
         Goal_store.transact_goal config ~goal_id:"goal-done" (fun goal ->
           Ok ({ goal with Goal_store.phase = Goal_phase.Completed }, ()))
       with
       | Ok ((_ : Goal_store.goal), ()) -> ()
       | Error error -> Alcotest.fail (Goal_store.write_error_to_string error));
      let board = Masc.Board.create_store ~base_path:t.base () in
      (match Masc.Board.reload_sub_boards board with
       | Ok (_ : int) -> ()
       | Error (path, error) -> Alcotest.failf "%s: %s" path (Printexc.to_string error));
      (match
         Masc.Board.create_sub_board board ~slug:"releases" ~name:"Releases" ~description:"" ~owner:"operator" ()
       with
       | Ok (_ : Masc.Board.sub_board) -> ()
       | Error error -> Alcotest.fail (Masc.Board.show_board_error error));
      let schedule schedule_id ~keeper ~delivery =
        let actor = { Schedule_domain.id = "operator"; kind = Schedule_domain.Human_operator; display_name = None } in
        match
          Schedule_service.create
            config
            ~now:0.
            ~runner_tick_sec:1.
            ~schedule_id
            ~requested_by:actor
            ~scheduled_by:actor
            ~due_at:4_000_000_000.
            ~payload:
              (`Assoc
                  [ "kind", `String "masc.keeper_wake"
                  ; ( "body"
                    , `Assoc
                        [ "keeper_name", `String keeper
                        ; "message", `String "Write the digest."
                        ; "delivery", `String delivery
                        ] )
                  ])
            ~source:Schedule_domain.Operator_request
            ()
        with
        | Ok (_ : Schedule_domain.schedule_request) -> ()
        | Error error -> Alcotest.fail (Schedule_service.service_error_to_string error)
      in
      let my_keeper = make_the_keeper router mine in
      let their_keeper = make_the_keeper router theirs in
      schedule "daily.digest" ~keeper:my_keeper ~delivery:"patchbay";
      schedule "queued" ~keeper:my_keeper ~delivery:"queue";
      schedule "their-digest" ~keeper:their_keeper ~delivery:"patchbay";
      let module U = Yojson.Safe.Util in
      let every = jacks_read router mine () in
      let with_ports_of address = strings_of "addresses" (group_of every address) in
      let digest = Patchbay_first_class.(module_addr_to_string (Mod_schedule "daily.digest")) in
      Alcotest.(check (list (list string)))
        "a Goal, a sub-board, and the one schedule that sends to the Patchbay and is mine to read"
        [ [ "domain:goals"; "goal:goal-open" ]; [ "domain:board"; "board:releases" ]; [ digest ] ]
        (List.map with_ports_of [ "goal:goal-open"; "board:releases"; digest ]);
      Alcotest.(check (list string))
        "a schedule's ports"
        [ {|{"port":"out.tick","produced":true,"operator_only":false,"own_keeper_only":false}|}
        ; {|{"port":"out.all","produced":true,"operator_only":false,"own_keeper_only":false}|}
        ]
        (List.map Yojson.Safe.to_string (U.to_list (U.member "out_ports" (group_of every digest))));
      Alcotest.(check (pair (list string) (list string)))
        "the finished Goal is apart, and every store was read"
        ([ "goal:goal-done" ], [])
        (strings_of "finished_goals" every, strings_of "unread_stores" every);
      let out_ports address =
        List.map
          (fun row ->
             match Patchbay_first_class.parse_out_jack (U.to_string (U.member "jack" row)) with
             | Ok jack -> Patchbay_first_class.out_port_to_string jack.Patchbay_first_class.port
             | Error reason -> Alcotest.fail reason)
          (U.to_list (U.member "out_jacks" (jacks_read router mine ~module_:address ())))
      in
      Alcotest.(check (list string))
        "it has the ports of domain:goals"
        (out_ports "domain:goals")
        (out_ports "goal:goal-done");
      Alcotest.(check (pair string string))
        "a schedule of another person's Keeper"
        ("true", module_not_offered "schedule:their-digest")
        (jack_answer router mine ~module_:"schedule:their-digest" ());
      Fs_compat.save_file (Goal_store.goals_path config) "{";
      Alcotest.(check (list string))
        "a Goal store the server cannot read is named"
        [ "goals" ]
        (strings_of "unread_stores" (jacks_read router mine ()))))
;;

(* A save that a jack is why is refused with the name of the tool that lists
   the jacks. A save refused for another reason is not. *)
let a_refused_jack_names_the_tool_that_lists_them () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let pat = person_pat router admin ~csrf:(csrf_of t admin) {|["read_state","use_tool"]|} in
    let refusal ?(more = "") ~from to_ =
      match
        tool_answer
          router
          pat
          "masc_my_patch_save"
          ~arguments:
            (`Assoc
                [ "patch_id", `String "draft"
                ; ( "toml"
                  , `String
                      (Printf.sprintf
                         "[patch]\nname = \"Draft\"\n\n[[cables]]\nid = \"c\"\nfrom = \"%s\"\nto = \"%s\"\n%s"
                         from
                         to_
                         more) )
                ])
      with
      | "true", text -> Yojson.Safe.Util.(to_string (member "error" (Yojson.Safe.from_string text)))
      | flag, text -> Alcotest.failf "the save answered %s %S" flag text
    in
    let names_the_tool reason = contains ~sub:"masc_my_patch_jacks" reason in
    List.iter
      (fun (label, expected, reason) -> Alcotest.(check bool) (label ^ ": " ^ reason) expected (names_the_tool reason))
      [ ( "a port the grammar does not know"
        , true
        , refusal ~from:"domain:tasks.out.task_created" "keeper:alpha.in.mailbox" )
      ; ( "a jack nothing sends on"
        , true
        , refusal ~from:"tool:masc_transition.out.called" "keeper:alpha.in.inbox" )
      ; ( "a key no cable has"
        , false
        , refusal ~from:"domain:tasks.out.task_created" "keeper:alpha.in.inbox" ~more:"colour = \"red\"\n" )
      ])
;;

(* End-to-end startup -> ready handoff for unified POST /mcp (#61175):
   - Stateful initialize while not engine_ready issues and binds Mcp-Session-Id.
   - Owner continues using it before and after engine_ready without re-initializing.
   - A tools/list sent before engine_ready is answered after it, with the engine's tools.
   - Cross-principal POST/DELETE are denied 403 without leaking session id or Set-Cookie.
   - Unknown valid Mcp-Session-Id on non-handshake startup POST returns 404.
   - Owner DELETE returns 204 and clears ownership. *)
let startup_mcp_initialize_session_handoff_to_ready_engine () =
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_workspace t.base
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock t.env in
      let mono_clock = Eio.Stdenv.mono_clock t.env in
      let net = Eio.Stdenv.net t.env in
      let proc_mgr = Eio.Stdenv.process_mgr t.env in
      let fs = Eio.Stdenv.fs t.env in
      Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
        let state =
          Masc.Mcp_server_eio.create_state_eio
            ~sw ~proc_mgr ~fs ~clock ~mono_clock ~net ~base_path:t.base
        in
        ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
        with_unified_router ~t ~sw (fun router ->
          let admin = fresh_browser () in
          Alcotest.(check int)
            "Admin signs in"
            200
            (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:901).status;
          let admin_csrf = csrf_of t admin in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":902}|})
          in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":903}|})
          in
          let worker1 = fresh_browser () in
          Alcotest.(check int) "Worker1 joins" 200 (sign_in t worker1 ~user_id:902).status;
          let worker1_csrf = csrf_of t worker1 in
          let worker2 = fresh_browser () in
          Alcotest.(check int) "Worker2 joins" 200 (sign_in t worker2 ~user_id:903).status;
          let worker2_csrf = csrf_of t worker2 in
          let worker1_bearer =
            [ "Authorization"
            , "Bearer " ^ pat_with router worker1 ~csrf:worker1_csrf {|["read_state","use_tool"]|}
            ]
          in
          let worker2_bearer =
            [ "Authorization"
            , "Bearer " ^ pat_with router worker2 ~csrf:worker2_csrf {|["read_state","use_tool"]|}
            ]
          in
          let init_body =
            rpc
              ~id:1
              "initialize"
              ~params:
                (`Assoc
                   [ "protocolVersion", `String "2025-06-18"
                   ; "capabilities", `Assoc []
                   ; "clientInfo", `Assoc [ "name", `String "startup-handoff"; "version", `String "1" ]
                   ])
          in
          let no_session_cookie_leak reply =
            List.exists
              (fun cookie -> contains ~sub:"mcp-session-id=" cookie)
              (all "set-cookie" reply)
          in
          let startup_init =
            mcp ~headers:worker1_bearer (fresh_browser ()) router init_body
          in
          Alcotest.(check int) ("startup initialize: " ^ startup_init.body) 200 startup_init.status;
          let startup_sid =
            match all "mcp-session-id" startup_init with
            | [ sid ] -> sid
            | [] | _ :: _ :: _ ->
              Alcotest.failf "expected one startup mcp-session-id in %S" startup_init.body
          in
          Fun.protect
            ~finally:(fun () -> Server_mcp_transport_http.forget_mcp_session startup_sid)
            (fun () ->
              let worker1_owner =
                Server_auth_context.actor_of_principal (Principal.Human (user_of t worker1))
              in
              Alcotest.(check (option string))
                "startup initialize binds session owner"
                (Some worker1_owner)
                (Server_mcp_transport_http.session_owner startup_sid);
              let worker1_session_headers =
                worker1_bearer @ [ "Mcp-Session-Id", startup_sid ]
              in
              let worker2_spoof_headers =
                worker2_bearer @ [ "Mcp-Session-Id", startup_sid ]
              in
              let notified =
                mcp
                  ~headers:worker1_session_headers
                  (fresh_browser ())
                  router
                  {|{"jsonrpc":"2.0","method":"notifications/initialized"}|}
              in
              Alcotest.(check (pair int string))
                "startup notifications/initialized"
                (202, "")
                (notified.status, notified.body);
              (* The owner asks for the tools while the engine starts. *)
              let startup_list, set_startup_list = Eio.Promise.create () in
              Eio.Fiber.fork ~sw (fun () ->
                Eio.Promise.resolve
                  set_startup_list
                  (send_async
                     ~clock
                     (fresh_browser ())
                     router
                     ~meth:"POST"
                     ~path:"/mcp"
                     ~headers:(mcp_headers @ worker1_session_headers)
                     ~body:(rpc ~id:2 "tools/list")
                     ()));
              let startup_spoof =
                mcp
                  ~headers:worker2_spoof_headers
                  (fresh_browser ())
                  router
                  (rpc ~id:3 "tools/list")
              in
              Alcotest.(check int)
                ("startup cross-principal POST 403: " ^ startup_spoof.body)
                403
                startup_spoof.status;
              Alcotest.(check (list string))
                "startup spoof 403 does not echo victim Mcp-Session-Id"
                []
                (all "mcp-session-id" startup_spoof);
              Alcotest.(check bool)
                "startup spoof 403 does not set victim mcp-session-id cookie"
                false
                (no_session_cookie_leak startup_spoof);
              let unknown_sid = Mcp_session.generate () in
              let startup_unknown =
                mcp
                  ~headers:(worker1_bearer @ [ "Mcp-Session-Id", unknown_sid ])
                  (fresh_browser ())
                  router
                  (rpc ~id:4 "tools/list")
              in
              Alcotest.(check int)
                ("startup unknown Mcp-Session-Id returns 404: " ^ startup_unknown.body)
                404
                startup_unknown.status;
              (* Transition the same router to engine_ready = true. *)
              (* Another asks with a PAT that is revoked while the request waits. *)
              let revoked_id, revoked_token =
                issue_pat router worker2 ~csrf:worker2_csrf {|["read_state"]|}
              in
              let revoked_list, set_revoked_list = Eio.Promise.create () in
              Eio.Fiber.fork ~sw (fun () ->
                Eio.Promise.resolve
                  set_revoked_list
                  (send_async
                     ~clock
                     (fresh_browser ())
                     router
                     ~meth:"POST"
                     ~path:"/mcp"
                     ~headers:(mcp_headers @ [ "Authorization", "Bearer " ^ revoked_token ])
                     ~body:(rpc ~id:8 "tools/list")
                     ()));
              Alcotest.(check int)
                "the PAT is revoked"
                204
                (send
                   worker2
                   router
                   ~meth:"DELETE"
                   ~path:("/api/v1/auth/pats/" ^ revoked_id)
                   ~headers:(changing ~csrf:worker2_csrf ()))
                  .status;
              Alcotest.(check (pair bool bool))
                "a tool list has no answer before the engine is ready"
                (false, false)
                (Eio.Promise.is_resolved startup_list, Eio.Promise.is_resolved revoked_list);
              Server_auth.publish_server_state state;
              Masc.Server_startup_state.mark_state_ready ();
              let waited_list = Eio.Promise.await startup_list in
              Alcotest.(check int)
                ("the tool list that waited: " ^ waited_list.body)
                200
                waited_list.status;
              List.iter
                (fun name ->
                  Alcotest.(check bool)
                    ("the tool list that waited includes " ^ name)
                    true
                    (contains ~sub:(Printf.sprintf "%S" name) waited_list.body))
                [ "masc_whoami"; "masc_status" ];
              let refused_list = Eio.Promise.await revoked_list in
              Alcotest.(check int)
                ("the tool list whose PAT was revoked: " ^ refused_list.body)
                401
                refused_list.status;
              let ready_list =
                send_async
                  ~clock
                  (fresh_browser ())
                  router
                  ~meth:"POST"
                  ~path:"/mcp"
                  ~headers:(mcp_headers @ worker1_session_headers)
                  ~body:(rpc ~id:5 "tools/list")
                  ()
              in
              Alcotest.(check int)
                ("ready tools/list reuses startup session: " ^ ready_list.body)
                200
                ready_list.status;
              Alcotest.(check bool)
                "ready tools/list includes masc_whoami"
                true
                (contains ~sub:"\"masc_whoami\"" ready_list.body);
              Alcotest.(check bool)
                "ready tools/list includes masc_my_keepers"
                true
                (contains ~sub:"\"masc_my_keepers\"" ready_list.body);
              Alcotest.(check bool)
                "ready tools/list includes masc_status"
                true
                (contains ~sub:"\"masc_status\"" ready_list.body);
              let ready_whoami =
                send_async
                  ~clock
                  (fresh_browser ())
                  router
                  ~meth:"POST"
                  ~path:"/mcp"
                  ~headers:(mcp_headers @ worker1_session_headers)
                  ~body:(call_whoami ~id:6 ())
                  ()
              in
              Alcotest.(check int)
                ("ready tools/call masc_whoami: " ^ ready_whoami.body)
                200
                ready_whoami.status;
              Alcotest.(check bool)
                "ready masc_whoami returns Worker1 principal"
                true
                (contains ~sub:(User_id.to_string (user_of t worker1)) ready_whoami.body);
              let ready_spoof_post =
                send
                  (fresh_browser ())
                  router
                  ~meth:"POST"
                  ~path:"/mcp"
                  ~headers:(mcp_headers @ worker2_spoof_headers)
                  ~body:(rpc ~id:7 "tools/list")
              in
              Alcotest.(check int)
                ("ready cross-principal POST 403: " ^ ready_spoof_post.body)
                403
                ready_spoof_post.status;
              Alcotest.(check (list string))
                "ready spoof POST 403 does not echo victim Mcp-Session-Id"
                []
                (all "mcp-session-id" ready_spoof_post);
              Alcotest.(check bool)
                "ready spoof POST 403 does not set victim mcp-session-id cookie"
                false
                (no_session_cookie_leak ready_spoof_post);
              let ready_spoof_delete =
                send
                  (fresh_browser ())
                  router
                  ~meth:"DELETE"
                  ~path:"/mcp"
                  ~headers:(mcp_headers @ worker2_spoof_headers)
              in
              Alcotest.(check int)
                ("ready cross-principal DELETE 403: " ^ ready_spoof_delete.body)
                403
                ready_spoof_delete.status;
              Alcotest.(check (list string))
                "ready spoof DELETE 403 does not echo victim Mcp-Session-Id"
                []
                (all "mcp-session-id" ready_spoof_delete);
              Alcotest.(check bool)
                "ready spoof DELETE 403 does not set victim mcp-session-id cookie"
                false
                (no_session_cookie_leak ready_spoof_delete);
              let owner_delete =
                send
                  (fresh_browser ())
                  router
                  ~meth:"DELETE"
                  ~path:"/mcp"
                  ~headers:(mcp_headers @ worker1_session_headers)
              in
              Alcotest.(check int)
                ("owner DELETE /mcp returns 204: " ^ owner_delete.body)
                204
                owner_delete.status;
              Alcotest.(check (option string))
                "owner DELETE clears session owner"
                None
                (Server_mcp_transport_http.session_owner startup_sid))))))
;;

let suites =
  [ ( "people over MCP"
    , [ Alcotest.test_case "a person calls MCP" `Quick a_person_calls_mcp
      ; Alcotest.test_case "a person keeps Keepers over MCP" `Quick a_person_keeps_keepers_over_mcp
      ; Alcotest.test_case "panel patches require an operator session" `Quick
          panel_patches_require_an_operator_session
      ; Alcotest.test_case "a person keeps patches over MCP" `Quick a_person_keeps_patches_over_mcp
      ; Alcotest.test_case
            "a patch names its cables that deliver nothing"
            `Quick
            a_patch_names_its_cables_that_deliver_nothing
      ; Alcotest.test_case
            "a save replaces only the revision it read"
            `Quick
            a_save_replaces_only_the_revision_it_read
      ; Alcotest.test_case "a person reads the jacks over MCP" `Quick a_person_reads_the_jacks_over_mcp
      ; Alcotest.test_case
            "the jack list names Goals, sub-boards and schedules"
            `Quick
            the_jack_list_names_goals_sub_boards_and_schedules
      ; Alcotest.test_case
            "a refused jack names the tool that lists them"
            `Quick
            a_refused_jack_names_the_tool_that_lists_them
      ; Alcotest.test_case
            "startup MCP initialize hands off owned session to ready engine"
            `Quick
            startup_mcp_initialize_session_handoff_to_ready_engine
      ] )
  ]
