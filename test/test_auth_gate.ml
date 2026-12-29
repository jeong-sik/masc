(* The gate of a multi-account request, on real files: a fresh installation
   in a temporary directory, its first Admin, a Member, two PATs of the Admin,
   a Service credential and two browser sessions. Each row sends one request
   to one kind of route and reads who it acts as, or why it is refused.
   No network. *)

open Masc
open Authz_types
open Authz_records
module B = Authz_bootstrap
module E = Authz_invite_event
module Login = Authz_login
module Z = Authz_zone
module G = Auth_gate
module Q = Authz_browser_request
module Bs = Authz_browser_session
module T = Authz_credential_token

let start_ms = 1_700_000_000_000

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture value rejected"
;;

let now_ms () = start_ms

(* Ids from a list, then fresh ones. *)
let drawing values =
  let left = ref values in
  let fresh = ref 0 in
  fun () ->
    match !left with
    | value :: rest ->
      left := rest;
      value
    | [] ->
      incr fresh;
      Printf.sprintf "%032x" !fresh
;;

let commit zone author kind body =
  match Z.commit zone { Z.author; kind; body } with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "record refused: %s" (Z.error_detail error)
;;

let invite zone author ~id ~token role =
  commit
    zone
    author
    Authz_record.Kind.Invite
    (get
       (E.to_body
          (E.Issued
             { invite_id = get (Invite_id.of_string id)
             ; token_digest = E.Token_digest.of_token token
             ; expires_at_ms = start_ms + 3_600_000
             ; role
             })))
;;

let join zone ~sub ~token =
  match
    Login.sign_in
      zone
      ~now_ms
      ~draw:(drawing [])
      ~identity:(get (Authz_external_identity.google ~sub))
      ~invite:(Some (E.Token_digest.of_token token))
  with
  | Ok (Login.Admitted { user_id; _ }) -> user_id
  | Ok (Login.Signed_in _) | Error _ -> Alcotest.failf "%s did not join" sub
;;

let session zone ~user_id ~id =
  match Bs.issue zone ~user_id ~draw:(drawing [ id ]) ~replaces:None with
  | Ok cookie -> Bs.Cookie.to_value cookie
  | Error error -> Alcotest.failf "no session: %s" (Authz_write.error_to_string error)
;;

let pat zone ~user_id ~id ~scope =
  match Authz_pat.issue zone ~user_id ~draw:(drawing [ id ]) ~scope ~expires_at_ms:None with
  | Ok token -> "Bearer " ^ T.Pat.to_string token
  | Error error -> Alcotest.failf "no PAT: %s" (Authz_write.error_to_string error)
;;

type credentials =
  { admin_session : string
  ; member_session : string
  ; player_session : string
  ; admin_pat : string
  ; read_only_pat : string
  ; service : string
  ; player_credential : string
  }

(* Runs [f] on the snapshot a decision rests on, taken after every credential
   is issued. *)
let with_credentials f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "auth-gate-" "" in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree root)
      (fun () ->
        let base = Filename.concat root "base" in
        Unix.mkdir base 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        (match
           B.fresh_bootstrap
             { B.base_path = base
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = store
             ; workspace_id = get (Workspace_id.of_string "workspace-1")
             ; now_ms
             }
         with
         | Ok (_ : B.completed) -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
        let log_path = Authz_log.path_of_base_path ~base_path:base in
        match Z.open_at_start ~changes:None ~now_ms ~log_path ~store_path:store with
        | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        | Ok zone ->
          let admin_token = String.make 64 'a' in
          let member_token = String.make 64 'b' in
          let player_token = String.make 64 'c' in
          invite zone Author.Local_operator ~id:"invite-admin" ~token:admin_token E.Admin;
          let admin = join zone ~sub:"111" ~token:admin_token in
          invite
            zone
            (Author.Authenticated (Principal.Human admin))
            ~id:"invite-member"
            ~token:member_token
            E.Member;
          let member = join zone ~sub:"222" ~token:member_token in
          invite
            zone
            (Author.Authenticated (Principal.Human admin))
            ~id:"invite-player"
            ~token:player_token
            E.Player;
          let player = join zone ~sub:"333" ~token:player_token in
          let read_only =
            { Authorization_scope.all with
              Authorization_scope.allowed_effects = Effect_scope.only (Effect.Set.singleton Effect.Read_state)
            }
          in
          let service =
            match
              Authz_service_credential.issue
                zone
                ~service_id:(get (Service_id.of_string "keeper-runner"))
                ~draw:(drawing [ "cred-1" ])
            with
            | Ok token -> "Bearer " ^ T.Service_credential.to_string token
            | Error error ->
              Alcotest.failf "no credential: %s" (Authz_write.error_to_string error)
          in
          let player_credential =
            match
              Authz_player_credential.issue
                zone
                ~author:(Author.Authenticated (Principal.Human admin))
                ~player_name:(get (Player_name.of_string "minsu"))
                ~expires_at_ms:(start_ms + 3_600_000)
                ~draw:(drawing [ "play-1" ])
            with
            | Ok token -> "Bearer " ^ T.Player_credential.to_string token
            | Error error ->
              Alcotest.failf "no player credential: %s" (Authz_write.error_to_string error)
          in
          let credentials =
            { admin_session = session zone ~user_id:admin ~id:"session-admin"
            ; member_session = session zone ~user_id:member ~id:"session-member"
            ; player_session = session zone ~user_id:player ~id:"session-player"
            ; admin_pat = pat zone ~user_id:admin ~id:"pat-all" ~scope:Authorization_scope.all
            ; read_only_pat = pat zone ~user_id:admin ~id:"pat-read" ~scope:read_only
            ; service
            ; player_credential
            }
          in
          match Z.read zone with
          | Ok trusted -> f trusted credentials
          | Error uncertain ->
            Alcotest.failf "the zone cannot be trusted: %s" (Z.uncertain_to_string uncertain)))
;;

type presented =
  | Nothing
  | Cookie of string
  | Bearer of string
  | Cookie_and_bearer of string * string
  | Query_token  (** a [token] in the query string, which the server only detects *)

let request ?(method_ = Q.Safe) presented =
  let authorization, session_cookies, query_credential =
    match presented with
    | Nothing -> [], [], false
    | Cookie value -> [], [ value ], false
    | Bearer field -> [ field ], [], false
    | Cookie_and_bearer (value, field) -> [ field ], [ value ], false
    | Query_token -> [], [], true
  in
  { G.credentials =
      { Authz_credential_presentation.authorization
      ; internal_token = []
      ; session_cookies
      ; query_credential
      }
  ; method_
  ; origin = Q.Same_origin
  ; csrf = None
  }
;;

let refused reason =
  (if G.is_unauthenticated reason then "401 " else "403 ") ^ G.reason_to_string reason
;;

let outcome trusted access request =
  match G.decide trusted ~now_ms:start_ms access request with
  | Ok G.Anonymous -> "anonymous"
  | Ok G.Judged_by_route -> "judged by its route"
  | Ok (G.Authenticated { G.role; binding; principal = _; pat_binding = _; narrowing = _ }) ->
    Printf.sprintf
      "%s by %s"
      (Masc_domain.agent_role_to_string role)
      (match binding with
       | G.Session id -> Session_id.to_string id
       | G.Pat id -> Pat_id.to_string id
       | G.Service_credential id -> Service_credential_id.to_string id
       | G.Player_credential id -> Player_credential_id.to_string id)
  | Error reason -> refused reason
;;

let add_task = Route_access.Tool { tool_name = "masc_add_task" }

let browser_refusal_codes () =
  with_credentials (fun trusted c ->
    let change = request ~method_:Q.Unsafe (Cookie c.member_session) in
    let check label access request expected =
      match G.decide trusted ~now_ms:start_ms access request with
      | Ok _ -> Alcotest.fail (label ^ " should be refused")
      | Error reason ->
        let answer = G.answer reason in
        let body = Yojson.Safe.from_string answer.body in
        Alcotest.(check int) label 403 (Login_routes.status_code answer.status);
        Alcotest.(check (option string)) "same readable refusal"
          (Some (G.reason_to_string reason)) (Json_util.get_string body "error");
        Alcotest.(check (option string)) "refresh code" expected (Json_util.get_string body "code")
    in
    check "missing" add_task change (Some "csrf_missing");
    check "different" add_task { change with csrf = Some "other" } (Some "csrf_invalid");
    check "origin" add_task { change with origin = Q.Other_origin } None;
    check "role" (Route_access.Permission Masc_domain.CanAdmin) (request (Cookie c.member_session)) None)
;;

let each_kind_of_route_judges_the_request () =
  with_credentials (fun trusted c ->
    let legacy = "Bearer " ^ String.make 64 'f' in
    (* The token of the MCP OAuth service, which no layer binds to a session
       yet (plan C5). *)
    let oauth_token = "Bearer mat_" ^ String.make 64 'f' in
    let rows =
      [ "public, nothing", Route_access.Always_public, request Nothing, "anonymous"
      ; ( "public, legacy bearer"
        , Route_access.Always_public
        , request (Bearer legacy)
        , refused G.Legacy_credential_forbidden )
      ; ( "ready read for anyone, Admin session"
        , Route_access.Ready_read Route_access.Anyone
        , request (Cookie c.admin_session)
        , "admin by session-admin" )
      ; ( "ready read for the signed in, nothing"
        , Route_access.Ready_read Route_access.Signed_in
        , request Nothing
        , refused G.Credential_required )
      ; "read, nothing", Route_access.Read_auth, request Nothing, refused G.Credential_required
      ; ( "read, Member session"
        , Route_access.Read_auth
        , request (Cookie c.member_session)
        , "worker by session-member" )
      ; "read, service", Route_access.Read_auth, request (Bearer c.service), "worker by cred-1"
      ; ( "read, read-only PAT"
        , Route_access.Read_auth
        , request (Bearer c.read_only_pat)
        , "admin by pat-read" )
      ; ( "read, session and PAT"
        , Route_access.Read_auth
        , request (Cookie_and_bearer (c.admin_session, c.admin_pat))
        , refused G.Several_credentials )
      ; ( "admin, Admin session"
        , Route_access.Permission Masc_domain.CanAdmin
        , request (Cookie c.admin_session)
        , "admin by session-admin" )
      ; ( "admin, Member session"
        , Route_access.Permission Masc_domain.CanAdmin
        , request (Cookie c.member_session)
        , refused (G.Permission_denied Masc_domain.CanAdmin) )
      ; ( "admin, PAT of the Admin"
        , Route_access.Permission Masc_domain.CanAdmin
        , request (Bearer c.admin_pat)
        , refused (G.Pat_admin_permission Masc_domain.CanAdmin) )
      ; "add task, PAT", add_task, request (Bearer c.admin_pat), "admin by pat-all"
      ; ( "add task, read-only PAT"
        , add_task
        , request (Bearer c.read_only_pat)
        , refused
            (G.Pat_scope_lacks { permission = Masc_domain.CanAddTask; effect_ = Effect.Use_tool }) )
      ; ( "add task, Member POST without CSRF"
        , add_task
        , request ~method_:Q.Unsafe (Cookie c.member_session)
        , refused (G.Session_refused Q.Csrf_missing) )
      ; ( "unregistered tool, Admin session"
        , Route_access.Tool { tool_name = "masc_no_such_tool" }
        , request (Cookie c.admin_session)
        , refused (G.Unregistered_tool "masc_no_such_tool") )
      ; ( "login route, nothing"
        , Route_access.Self_authenticated Route_access.Browser_session
        , request Nothing
        , "judged by its route" )
      ; ( "MCP endpoint of a person, nothing"
        , Route_access.Self_authenticated Route_access.Person_mcp
        , request Nothing
        , "judged by its route" )
      ; ( "multi-account dashboard bridge, nothing"
        , Route_access.Self_authenticated Route_access.Multi_account_dashboard
        , request Nothing
        , "judged by its route" )
      ; ( "read, MCP OAuth token"
        , Route_access.Read_auth
        , request (Bearer oauth_token)
        , refused G.Mcp_oauth_token_not_bound )
      ; ( "own provider, nothing"
        , Route_access.Manage_own_provider
        , request Nothing
        , refused G.Credential_required )
      ; ( "own provider, session and PAT"
        , Route_access.Manage_own_provider
        , request (Cookie_and_bearer (c.admin_session, c.admin_pat))
        , refused G.Several_credentials )
      ; ( "own provider, MCP OAuth token"
        , Route_access.Manage_own_provider
        , request (Bearer oauth_token)
        , refused G.Mcp_oauth_token_not_bound )
      ; ( "own provider, Member session"
        , Route_access.Manage_own_provider
        , request (Cookie c.member_session)
        , "worker by session-member" )
      ; ( "own provider, Admin session"
        , Route_access.Manage_own_provider
        , request (Cookie c.admin_session)
        , "admin by session-admin" )
      ; "own provider, PAT", Route_access.Manage_own_provider, request (Bearer c.admin_pat), "admin by pat-all"
      ; ( "own provider, read-only PAT"
        , Route_access.Manage_own_provider
        , request (Bearer c.read_only_pat)
        , refused G.Pat_scope_lacks_own_provider )
      ; ( "own provider, service"
        , Route_access.Manage_own_provider
        , request (Bearer c.service)
        , refused (G.Service_owns_no_provider (get (Service_id.of_string "keeper-runner"))) )
      ; ( "own keeper, nothing"
        , Route_access.Manage_own_keeper
        , request Nothing
        , refused G.Credential_required )
      ; ( "own keeper, session and PAT"
        , Route_access.Manage_own_keeper
        , request (Cookie_and_bearer (c.admin_session, c.admin_pat))
        , refused G.Several_credentials )
      ; ( "own keeper, MCP OAuth token"
        , Route_access.Manage_own_keeper
        , request (Bearer oauth_token)
        , refused G.Mcp_oauth_token_not_bound )
      ; ( "own keeper, Member session"
        , Route_access.Manage_own_keeper
        , request (Cookie c.member_session)
        , "worker by session-member" )
      ; "own keeper, PAT", Route_access.Manage_own_keeper, request (Bearer c.admin_pat), "admin by pat-all"
      ; ( "own keeper, read-only PAT"
        , Route_access.Manage_own_keeper
        , request (Bearer c.read_only_pat)
        , refused G.Pat_scope_lacks_own_keeper )
      ; ( "own keeper, service"
        , Route_access.Manage_own_keeper
        , request (Bearer c.service)
        , refused (G.Service_owns_no_keeper (get (Service_id.of_string "keeper-runner"))) )
      (* D2: Player session and Player credential hold ONLY CanPlayMachine. *)
      ; ( "play machine, Player session"
        , Route_access.Permission Masc_domain.CanPlayMachine
        , request (Cookie c.player_session)
        , "player by session-player" )
      ; ( "play machine, Player credential"
        , Route_access.Permission Masc_domain.CanPlayMachine
        , request (Bearer c.player_credential)
        , "player by play-1" )
      ; ( "read, Player session"
        , Route_access.Read_auth
        , request (Cookie c.player_session)
        , refused (G.Permission_denied Masc_domain.CanReadState) )
      ; ( "read, Player credential"
        , Route_access.Read_auth
        , request (Bearer c.player_credential)
        , refused (G.Permission_denied Masc_domain.CanReadState) )
      ; ( "admin, Player session"
        , Route_access.Permission Masc_domain.CanAdmin
        , request (Cookie c.player_session)
        , refused (G.Permission_denied Masc_domain.CanAdmin) )
      ; ( "admin, Player credential"
        , Route_access.Permission Masc_domain.CanAdmin
        , request (Bearer c.player_credential)
        , refused (G.Permission_denied Masc_domain.CanAdmin) )
      ; ( "add task, Player credential"
        , add_task
        , request (Bearer c.player_credential)
        , refused (G.Permission_denied Masc_domain.CanAddTask) )
      ; ( "own provider, Player session"
        , Route_access.Manage_own_provider
        , request (Cookie c.player_session)
        , refused G.Player_owns_no_provider )
      ; ( "own provider, Player credential"
        , Route_access.Manage_own_provider
        , request (Bearer c.player_credential)
        , refused G.Player_owns_no_provider )
      ; ( "own keeper, Player session"
        , Route_access.Manage_own_keeper
        , request (Cookie c.player_session)
        , refused G.Player_owns_no_keeper )
      ; ( "own keeper, Player credential"
        , Route_access.Manage_own_keeper
        , request (Bearer c.player_credential)
        , refused G.Player_owns_no_keeper )
      ]
    in
    List.iter
      (fun (label, access, request, expected) ->
        Alcotest.(check string) label expected (outcome trusted access request))
      rows)
;;

(* Both language-server routes are the operator's (RFC
   keeper-lsp-runs-inside-the-sandbox D5): an answer carries a Keeper's
   files, and a question starts a server in that Keeper's sandbox. The
   question route is read from its registration, the proxy from the
   permission its upgrade handler asks for. *)
let the_language_server_routes_are_the_operators () =
  with_credentials (fun trusted c ->
    let question =
      match
        Http_server_eio.Router.resolve
          (Server_routes_http_routes_workspace.add_routes (Http_server_eio.Router.create ()))
          (Httpun.Request.create `GET "/api/v1/lsp/question")
      with
      | `Matched route -> route.Http_server_eio.Router.access
      | `Method_not_allowed | `Not_found -> Alcotest.fail "no GET /api/v1/lsp/question route"
    in
    List.iter
      (fun (route, access) ->
        List.iter
          (fun (who, presented, expected) ->
            Alcotest.(check string)
              (route ^ ", " ^ who)
              expected
              (outcome trusted access (request presented)))
          [ "Admin session", Cookie c.admin_session, "admin by session-admin"
          ; ( "Member session"
            , Cookie c.member_session
            , refused (G.Permission_denied Masc_domain.CanAdmin) )
          ; ( "PAT of the Admin"
            , Bearer c.admin_pat
            , refused (G.Pat_admin_permission Masc_domain.CanAdmin) )
          ; "token in the query", Query_token, refused G.Query_credential
          ])
      [ "question", question
      ; "proxy upgrade", Route_access.Token_permission Server_ide_lsp_proxy.upgrade_permission
      ])
;;

(* The who-am-I route of the localhost preview reads the same gate. *)
let the_preview_whoami_names_the_principal () =
  with_credentials (fun trusted c ->
    let answer presented =
      let { Login_routes.status; body; headers = _; refusal = _ } =
        Auth_preview.whoami trusted ~now_ms:start_ms (request presented)
      in
      let json = Yojson.Safe.from_string body in
      let field name = Yojson.Safe.Util.member name json in
      match status with
      | Login_routes.Ok_200 ->
        Printf.sprintf
          "200 %s %s by %s"
          (Yojson.Safe.Util.to_string (field "role"))
          (Yojson.Safe.Util.to_string (Yojson.Safe.Util.member "kind" (field "principal")))
          (Yojson.Safe.Util.to_string (Yojson.Safe.Util.member "kind" (field "binding")))
      | other ->
        Printf.sprintf
          "%d %s"
          (Login_routes.status_code other)
          (Yojson.Safe.Util.to_string (field "error"))
    in
    let legacy = "Bearer " ^ String.make 64 'f' in
    List.iter
      (fun (label, presented, expected) ->
        Alcotest.(check string) label expected (answer presented))
      [ "Admin session", Cookie c.admin_session, "200 admin human by session"
      ; "Member session", Cookie c.member_session, "200 worker human by session"
      ; ( "Player session denied workspace whoami"
        , Cookie c.player_session
        , "403 " ^ G.reason_to_string (G.Permission_denied Masc_domain.CanReadState) )
      ; ( "Player credential denied workspace whoami"
        , Bearer c.player_credential
        , "403 " ^ G.reason_to_string (G.Permission_denied Masc_domain.CanReadState) )
      ; "service", Bearer c.service, "200 worker service by service_credential"
      ; "nothing", Nothing, "401 " ^ G.reason_to_string G.Credential_required
      ; "legacy bearer", Bearer legacy, "401 " ^ G.reason_to_string G.Legacy_credential_forbidden
      ];
    (* A person signs in with a provider, and the answer names it. A service
       signs in nowhere, and a refusal names nobody. *)
    let provider presented =
      let { Login_routes.status = _; body; headers = _; refusal = _ } =
        Auth_preview.whoami trusted ~now_ms:start_ms (request presented)
      in
      match Yojson.Safe.Util.member "identity_provider" (Yojson.Safe.from_string body) with
      | `String provider -> Some provider
      | `Null -> None
      | other -> Alcotest.failf "identity_provider is not a string: %s" (Yojson.Safe.to_string other)
    in
    List.iter
      (fun (label, presented, expected) ->
        Alcotest.(check (option string)) label expected (provider presented))
      [ "Admin session", Cookie c.admin_session, Some "google"
      ; "Member session", Cookie c.member_session, Some "google"
      ; "service", Bearer c.service, None
      ; "nothing", Nothing, None
      ])
;;

let permission_set_narrows_member_across_paths_and_role_transitions () =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "auth-gate-ps-" "" in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree root)
      (fun () ->
        let base = Filename.concat root "base" in
        Unix.mkdir base 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        (match
           B.fresh_bootstrap
             { B.base_path = base
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = store
             ; workspace_id = get (Workspace_id.of_string "workspace-1")
             ; now_ms
             }
         with
         | Ok (_ : B.completed) -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
        let log_path = Authz_log.path_of_base_path ~base_path:base in
        let zone =
          match Z.open_at_start ~changes:None ~now_ms ~log_path ~store_path:store with
          | Ok zone -> zone
          | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        in
        let admin_token = String.make 64 'a' in
        let member1_token = String.make 64 'b' in
        let member2_token = String.make 64 'c' in
        invite zone Author.Local_operator ~id:"inv-admin" ~token:admin_token E.Admin;
        let admin = join zone ~sub:"admin-1" ~token:admin_token in
        let admin_author = Author.Authenticated (Principal.Human admin) in
        invite zone admin_author ~id:"inv-m1" ~token:member1_token E.Member;
        let member1 = join zone ~sub:"member-1" ~token:member1_token in
        invite zone admin_author ~id:"inv-m2" ~token:member2_token E.Member;
        let member2 = join zone ~sub:"member-2" ~token:member2_token in
        let m1_session = session zone ~user_id:member1 ~id:"sess-m1" in
        let m2_session = session zone ~user_id:member2 ~id:"sess-m2" in
        let m1_pat = pat zone ~user_id:member1 ~id:"pat-m1" ~scope:Authorization_scope.all in
        let ps_id = get (Permission_set_id.of_string "ps-read-only") in
        let ps_name = get (Authz_permission_set_event.Name.of_string "read only") in
        commit
          zone
          admin_author
          Authz_record.Kind.Permission_set
          (get
             (Authz_permission_set_event.to_body
                (Authz_permission_set_event.Created
                   { permission_set_id = ps_id
                   ; definition =
                       { name = ps_name
                       ; permissions =
                           Authz_permission_set_event.Permissions.of_list
                             [ Masc_domain.CanReadState ]
                       ; scope =
                           { runtimes = Runtime_scope.all
                           ; allowed_effects = Effect_scope.all
                           }
                       }
                   })));
        commit
          zone
          admin_author
          Authz_record.Kind.Permission_set_attachment
          (get
             (Authz_permission_set_attachment_event.to_body
                (Authz_permission_set_attachment_event.Attached
                   { user_id = member1; permission_set_id = ps_id })));
        let snapshot () =
          match Z.read zone with
          | Ok trusted -> trusted
          | Error err -> Alcotest.fail (Z.uncertain_to_string err)
        in
        let join_action =
          match
            Play_room.parse_action
              (`Assoc
                 [ "action", `String "join"
                 ; "client_id", `String "tab-1"
                 ; "machine", `String "dos"
                 ])
          with
          | Ok action -> action
          | Error err -> Alcotest.fail (Play_room.error_message err)
        in
        let trusted = snapshot () in
        (* What whoami tells a person of the set they are judged with. *)
        let whoami_says trusted cookie =
          let { Login_routes.body; status = _; headers = _; refusal = _ } =
            Auth_preview.whoami trusted ~now_ms:start_ms (request (Cookie cookie))
          in
          match
            List.assoc_opt "permission_set" (Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string body))
          with
          | Some `Null -> "no set"
          | Some (`Assoc [ ("name", `String name); ("narrowed_permissions", `List cut) ]) ->
            let cuts permission =
              List.exists
                (Yojson.Safe.equal (`String (Masc_domain.permission_to_string permission)))
                cut
            in
            Printf.sprintf
              "%s, cuts reading: %b, cuts adding a task: %b"
              name
              (cuts Masc_domain.CanReadState)
              (cuts Masc_domain.CanAddTask)
          | Some _ | None -> Alcotest.failf "whoami does not say it in %S" body
        in
        (* 1. Unattached Member2 is unchanged across HTTP gate, MCP tool check, and Play Room. *)
        Alcotest.(check string)
          "whoami of unattached Member2"
          "no set"
          (whoami_says trusted m2_session);
        Alcotest.(check string)
          "unattached Member2 adds task over HTTP gate"
          "worker by sess-m2"
          (outcome trusted add_task (request (Cookie m2_session)));
        (match G.decide trusted ~now_ms:start_ms Route_access.Read_auth (request (Cookie m2_session)) with
         | Ok (G.Authenticated m2_caller) ->
           Alcotest.(check bool)
             "unattached Member2 runs masc_add_task over MCP"
             true
             (Result.is_ok
                (Auth.authorize_tool_for_principal
                   ~agent_name:(G.actor_of_principal m2_caller.principal)
                   ~role:m2_caller.role
                   ~pat_binding:m2_caller.pat_binding
                   ~narrowing:m2_caller.narrowing
                   ~tool_name:"masc_add_task"));
           Alcotest.(check bool)
             "unattached Member2 joins Play Room"
             true
             (Result.is_ok
                (Play_room_presence.perform_http
                   ~base_path:base
                   ~agent_name:(G.actor_of_principal m2_caller.principal)
                   ~role:m2_caller.role
                   ~narrowing:m2_caller.narrowing
                   join_action))
         | Ok (G.Anonymous | G.Judged_by_route) | Error _ ->
           Alcotest.fail "unattached Member2 must authenticate");
        (* 2. Narrowed Member1 is allowed CanReadState, refused CanAddTask & CanPlayMachine. *)
        Alcotest.(check string)
          "whoami of narrowed Member1"
          "read only, cuts reading: false, cuts adding a task: true"
          (whoami_says trusted m1_session);
        Alcotest.(check string)
          "narrowed Member1 reads state over HTTP gate"
          "worker by sess-m1"
          (outcome trusted Route_access.Read_auth (request (Cookie m1_session)));
        Alcotest.(check string)
          "narrowed Member1 refused CanAddTask over HTTP gate with Permission_set_lacks"
          (refused
             (G.Permission_set_lacks
                { permission = Masc_domain.CanAddTask; permission_set_name = "read only" }))
          (outcome trusted add_task (request (Cookie m1_session)));
        Alcotest.(check string)
          "narrowed Member1 refused CanAdmin by role before permission set"
          (refused (G.Permission_denied Masc_domain.CanAdmin))
          (outcome trusted (Route_access.Permission Masc_domain.CanAdmin) (request (Cookie m1_session)));
        (match G.decide trusted ~now_ms:start_ms Route_access.Read_auth (request (Cookie m1_session)) with
         | Ok (G.Authenticated m1_caller) ->
           let agent_name = G.actor_of_principal m1_caller.principal in
           Alcotest.(check bool)
             "narrowed Member1 runs masc_status over MCP"
             true
             (Result.is_ok
                (Auth.authorize_tool_for_principal
                   ~agent_name
                   ~role:m1_caller.role
                   ~pat_binding:m1_caller.pat_binding
                   ~narrowing:m1_caller.narrowing
                   ~tool_name:"masc_status"));
           (match
              Auth.authorize_tool_for_principal
                ~agent_name
                ~role:m1_caller.role
                ~pat_binding:m1_caller.pat_binding
                ~narrowing:m1_caller.narrowing
                ~tool_name:"masc_add_task"
            with
            | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden { action; agent = _ })) ->
              Alcotest.(check string)
                "MCP refusal matches RFC 2.3 format"
                "masc_add_task (permission set read only lacks CanAddTask)"
                action
            | Ok () -> Alcotest.fail "expected Forbidden for narrowed Member1 masc_add_task"
            | Error err ->
              Alcotest.failf
                "expected Forbidden for narrowed Member1 masc_add_task, got %s"
                (Masc_domain.masc_error_to_string err));
           (match
              Play_room_presence.perform_http
                ~base_path:base
                ~agent_name
                ~role:m1_caller.role
                ~narrowing:m1_caller.narrowing
                join_action
            with
            | Error (Play_room.Invalid_request msg) ->
              Alcotest.(check string)
                "Play Room refusal names permission set"
                "play room presence is not permitted (permission set read only lacks CanPlayMachine)"
                msg
            | Ok _ | Error (Play_room.Conflict _ | Play_room.Unavailable _) ->
              Alcotest.fail "expected Play Room refusal for narrowed Member1")
         | Ok (G.Anonymous | G.Judged_by_route) | Error _ ->
           Alcotest.fail "narrowed Member1 must authenticate for Read_auth");
        (* 3. Promoting Member1 to Admin lifts narrowing (including on PAT). *)
        commit
          zone
          admin_author
          Authz_record.Kind.Admin_assignment
          (get (Authz_admin_event.to_body (Authz_admin_event.Granted { user_id = member1 })));
        let trusted_promoted = snapshot () in
        Alcotest.(check string)
          "whoami of promoted Admin"
          "no set"
          (whoami_says trusted_promoted m1_session);
        Alcotest.(check string)
          "promoted Admin adds task over HTTP gate"
          "admin by sess-m1"
          (outcome trusted_promoted add_task (request (Cookie m1_session)));
        Alcotest.(check string)
          "promoted Admin holds CanAdmin over HTTP gate"
          "admin by sess-m1"
          (outcome
             trusted_promoted
             (Route_access.Permission Masc_domain.CanAdmin)
             (request (Cookie m1_session)));
        Alcotest.(check string)
          "promoted Admin PAT is not narrowed by dormant set"
          "admin by pat-m1"
          (outcome trusted_promoted add_task (request (Bearer m1_pat)));
        (* 4. Revoking Admin restores the dormant permission-set narrowing. *)
        commit
          zone
          admin_author
          Authz_record.Kind.Admin_assignment
          (get
             (Authz_admin_event.to_body
                (Authz_admin_event.Revoked
                   { user_id = member1; cause = Authz_admin_event.Operational })));
        let trusted_demoted = snapshot () in
        Alcotest.(check string)
          "demoted Member1 is narrowed again over HTTP gate"
          (refused
             (G.Permission_set_lacks
                { permission = Masc_domain.CanAddTask; permission_set_name = "read only" }))
          (outcome trusted_demoted add_task (request (Cookie m1_session)));
        Alcotest.(check string)
          "demoted Member1 PAT is narrowed again"
          (refused
             (G.Permission_set_lacks
                { permission = Masc_domain.CanAddTask; permission_set_name = "read only" }))
          (outcome trusted_demoted add_task (request (Bearer m1_pat)));
        (* 5. Whoever joins through an invitation or an allowlist entry that names
           the set is narrowed on their first request: no attachment was written
           for them. *)
        let written label = function
          | Ok value -> value
          | Error error -> Alcotest.failf "%s: %s" label (Authz_write.error_to_string error)
        in
        let invitation =
          written
            "the invitation"
            (Authz_invite.issue
               zone
               ~admin
               ~draw:(drawing [ "inv-m3"; String.make 64 'd' ])
               ~now_ms
               (Authz_invite.Narrowed_member ps_id))
        in
        let (_ : Authz_allowlist.registered) =
          written
            "the entry"
            (Authz_allowlist.register
               zone
               ~admin
               ~draw:(drawing [ "entry-m4" ])
               ~narrowed_to:(Some ps_id)
               (get (Authz_external_identity.google ~sub:"member-4")))
        in
        List.iter
          (fun (label, name, invite) ->
            let user_id =
              match
                Login.sign_in
                  zone
                  ~now_ms
                  ~draw:(drawing [ "user-" ^ name; "ns-" ^ name ])
                  ~identity:(get (Authz_external_identity.google ~sub:name))
                  ~invite
              with
              | Ok (Login.Admitted { user_id; _ }) -> user_id
              | Ok (Login.Signed_in _) | Error _ -> Alcotest.failf "%s did not join" label
            in
            let session_id = "sess-" ^ name in
            let cookie = session zone ~user_id ~id:session_id in
            let first_request access = outcome (snapshot ()) access (request (Cookie cookie)) in
            Alcotest.(check string)
              (label ^ " adds no task")
              (refused
                 (G.Permission_set_lacks
                    { permission = Masc_domain.CanAddTask; permission_set_name = "read only" }))
              (first_request add_task);
            Alcotest.(check string)
              (label ^ " reads")
              ("worker by " ^ session_id)
              (first_request Route_access.Read_auth))
          [ ( "who came with the invitation"
            , "member-3"
            , Some (E.Token_digest.of_token invitation.Authz_invite.token) )
          ; "who is on the allowlist", "member-4", None
          ]))
;;

let () =
  Alcotest.run
    "auth_gate"
    [ ( "decide"
      , [ Alcotest.test_case
            "each kind of route judges the request"
            `Quick
            each_kind_of_route_judges_the_request
        ; Alcotest.test_case "only token refusals carry a refresh code" `Quick browser_refusal_codes
        ; Alcotest.test_case
            "the preview whoami names the principal"
            `Quick
            the_preview_whoami_names_the_principal
        ; Alcotest.test_case
            "the language-server routes are the operator's"
            `Quick
            the_language_server_routes_are_the_operators
        ; Alcotest.test_case
            "permission set narrows member across paths and role transitions"
            `Quick
            permission_set_narrows_member_across_paths_and_role_transitions
        ] )
    ]
;;
