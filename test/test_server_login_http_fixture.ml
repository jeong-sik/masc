open Authz_types

module B = Authz_bootstrap
module E = Authz_invite_event
module Http = Masc.Http_server_eio
module Q = Authz_browser_request
module R = Login_routes
module Z = Authz_zone

let start_ms = 1_700_000_000_000

let admin_token = String.make 64 'a'

let client_id = "Iv1.test-client"

let client_secret = "github-secret-1"

let redirect_uri = "https://masc.example/auth/github/callback"

let same_origin = "http://127.0.0.1:8935"

let get_ok = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture value rejected"
;;

let fresh = ref 0

let draw () =
  incr fresh;
  Printf.sprintf "%064x" !fresh
;;

let contains ~sub text =
  let n = String.length sub in
  let rec at i = i + n <= String.length text && (String.equal (String.sub text i n) sub || at (i + 1)) in
  at 0
;;

(* The text before and after the first [on]. *)
let split_once ~on text =
  let n = String.length on in
  let rec find i =
    if i + n > String.length text
    then None
    else if String.equal (String.sub text i n) on
    then Some (String.sub text 0 i, String.sub text (i + n) (String.length text - i - n))
    else find (i + 1)
  in
  find 0
;;

(* ---- GitHub, as the test plays it ---- *)

type github =
  { grants : (string, string * int) Hashtbl.t  (** A code: the S256 challenge and the user. *)
  ; tokens : (string, int) Hashtbl.t
  ; issued : int ref
  }

let answer ?(status = 200) body = Ok { Login_transport.status; headers = []; body }

let form_field body name =
  Option.bind (List.assoc_opt name (Uri.query_of_encoded body)) (function
    | [ value ] -> Some value
    | [] | _ :: _ :: _ -> None)
;;

let s256 verifier =
  Digestif.SHA256.(digest_string verifier |> to_raw_string)
  |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
;;

let github_get g ~url ~headers =
  if not (String.equal url Github_oauth.user_url)
  then Alcotest.failf "a GET of %s" url
  else (
    let bearer =
      List.find_map
        (fun (name, value) ->
          if String.equal (String.lowercase_ascii name) "authorization" then Some value else None)
        headers
    in
    match
      Hashtbl.fold
        (fun token user_id found -> if bearer = Some ("Bearer " ^ token) then Some user_id else found)
        g.tokens
        None
    with
    | Some user_id -> answer (Printf.sprintf {|{"login":"someone","id":%d}|} user_id)
    | None -> answer ~status:401 {|{"message":"Bad credentials"}|})
;;

(* A code is spent by its first request, and the verifier must be the one whose
   S256 the authorization request carried. *)
let github_post g ~url ~headers:_ ~body =
  if not (String.equal url Github_oauth.token_url)
  then Alcotest.failf "a POST to %s" url
  else (
    let field = form_field body in
    let code = Option.value (field "code") ~default:"" in
    match Hashtbl.find_opt g.grants code with
    | Some (challenge, user_id)
      when field "client_secret" = Some client_secret
           && Option.map s256 (field "code_verifier") = Some challenge ->
      Hashtbl.remove g.grants code;
      let token = Printf.sprintf "gho_%d" (Hashtbl.length g.tokens + 1) in
      Hashtbl.replace g.tokens token user_id;
      answer (Yojson.Safe.to_string (`Assoc [ "access_token", `String token; "token_type", `String "bearer" ]))
    | Some _ | None -> answer {|{"error":"bad_verification_code"}|})
;;

(* ---- HTTP/1 over the router ---- *)

type reply =
  { status : int
  ; headers : (string * string) list  (** Lowercase names, in the order written. *)
  ; body : string
  }

let authority =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> Alcotest.fail "no loopback authority"
;;

let parse raw =
  match split_once ~on:"\r\n\r\n" raw with
  | None -> Alcotest.failf "no HTTP answer in %S" raw
  | Some (head, body) ->
    (match List.map String.trim (String.split_on_char '\n' head) with
     | [] -> Alcotest.failf "no status line in %S" raw
     | status_line :: lines ->
       let status =
         match String.split_on_char ' ' status_line with
         | (_ : string) :: code :: (_ : string list) -> int_of_string code
         | [] | [ _ ] -> Alcotest.failf "the status line %S" status_line
       in
       let header line =
         match split_once ~on:": " line with
         | Some (name, value) -> String.lowercase_ascii name, value
         | None -> Alcotest.failf "the header line %S" line
       in
       { status; headers = List.map header lines; body })
;;

let open_exchange ?peer_is_loopback ~authority router ~meth ~path ~headers ~body =
  Server_request_authority.with_current ?peer_is_loopback authority (fun () ->
    let output = Buffer.create 1024 in
    let connection =
      Httpun.Server_connection.create (fun reqd -> Http.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
    in
    let lines = String.concat "" (List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") headers) in
    let raw =
      Printf.sprintf
        "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: %d\r\n\r\n%s"
        meth
        path
        lines
        (String.length body)
        body
    in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    let (_ : int) = Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input) in
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              total + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
      | `Yield -> false
      | `Close (_ : int) -> true
    in
    output, drain)
;;

let exchange_with_authority ~authority router ~meth ~path ~headers ~body =
  let output, drain = open_exchange ~authority router ~meth ~path ~headers ~body in
  ignore (drain () : bool);
  parse (Buffer.contents output)
;;

let exchange router ~meth ~path ~headers ~body =
  exchange_with_authority ~authority router ~meth ~path ~headers ~body
;;

(* ---- a browser ---- *)

type browser = { mutable cookies : (string * string) list }

let fresh_browser () = { cookies = [] }

(* The person routes outside the account server have no observer stream. *)
let no_observer_position _ ~now_ms:_ ~request_authority:_ _ = None

let all name reply = List.filter_map (fun (key, value) -> if String.equal key name then Some value else None) reply.headers

let one name reply =
  match all name reply with
  | [ value ] -> value
  | values -> Alcotest.failf "%d values of %s in a %d" (List.length values) name reply.status
;;

let cookie_of line =
  let pair =
    match String.split_on_char ';' line with
    | first :: (_ : string list) -> first
    | [] -> line
  in
  match split_once ~on:"=" pair with
  | Some cookie -> cookie
  | None -> Alcotest.failf "a set-cookie with no value: %S" line
;;

let keep browser reply =
  List.iter
    (fun line ->
      let name, value = cookie_of line in
      let others = List.remove_assoc name browser.cookies in
      browser.cookies <- (if String.equal value "" then others else (name, value) :: others))
    (all "set-cookie" reply)
;;

let cookie_headers browser =
  match browser.cookies with
  | [] -> []
  | cookies -> [ "Cookie", String.concat "; " (List.map (fun (name, value) -> name ^ "=" ^ value) cookies) ]
;;

let send ?(headers = []) ?(body = "") browser router ~meth ~path =
  let headers = cookie_headers browser @ headers in
  let reply = exchange router ~meth ~path ~headers ~body in
  keep browser reply;
  reply
;;

let member name reply =
  match Yojson.Safe.from_string reply.body with
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> Alcotest.failf "the answer %S is not a JSON object" reply.body
;;

(* The headers of a request that changes something. *)
let changing ?(origin = Some same_origin) ?csrf () =
  Option.to_list (Option.map (fun origin -> "Origin", origin) origin)
  @ Option.to_list (Option.map (fun token -> Q.csrf_header, token) csrf)
;;

(* ---- the installation ---- *)

type installation =
  { router : Http.Router.t
  ; routes : R.t
  ; github : github
  ; base : string
  ; env : Eio_unix.Stdenv.base
  ; sw : Eio.Switch.t
  }

let start_instant =
  match Ptime.of_float_s (Float.of_int start_ms /. 1000.) with
  | Some instant -> instant
  | None -> Alcotest.fail "the clock left the range of Ptime"
;;

(* Login receipts live under the configuration directory of the user, so an
   installation has its own. *)
let config_home = "XDG_CONFIG_HOME"

(* The process has one Board store, bound to the first BasePath that opens it,
   and a second BasePath is refused (#47388). [f] starts and ends with no Board
   store bound. *)
let with_unbound_board f =
  let unbind () =
    Masc.Board_dispatch.reset_for_test ();
    Masc.Board.reset_global_for_test ()
  in
  unbind ();
  Fun.protect ~finally:unbind f
;;

let with_installation f =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
    let root = Filename.temp_dir "server-login-http-" "" in
    let previous = Sys.getenv_opt config_home in
    Fun.protect
      ~finally:(fun () ->
        (match previous with
         | Some value -> Unix.putenv config_home value
         | None -> Unix.unsetenv config_home);
        Fs_compat.remove_tree root)
      (fun () ->
        with_unbound_board
        @@ fun () ->
        Unix.putenv config_home (Filename.concat root "xdg");
        let base = Filename.concat root "base" in
        Unix.mkdir base 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        let now_ms () = start_ms in
        (match
           B.fresh_bootstrap
             { B.base_path = base
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = store
             ; workspace_id = get_ok (Workspace_id.of_string "workspace-1")
             ; now_ms
             }
         with
         | Ok (_ : B.completed) -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
        match Z.open_at_start ~changes:None ~now_ms ~log_path:(Authz_log.path_of_base_path ~base_path:base) ~store_path:store with
        | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        | Ok zone ->
          (match
             Z.commit
               zone
               { Z.author = Authz_records.Author.Local_operator
               ; kind = Authz_record.Kind.Invite
               ; body =
                   get_ok
                     (E.to_body
                        (E.Issued
                           { invite_id = get_ok (Invite_id.of_string "invite-admin")
                           ; token_digest = E.Token_digest.of_token admin_token
                           ; expires_at_ms = start_ms + 3_600_000
                           ; role = E.Admin
                           }))
               }
           with
           | Ok (_ : Z.committed) -> ()
           | Error error -> Alcotest.failf "invitation refused: %s" (Z.error_detail error));
          let client =
            match Login_client.make ~client_id ~client_secret ~redirect_uri with
            | Ok client -> client
            | Error error -> Alcotest.fail (Login_client.error_to_string error)
          in
          let github = { grants = Hashtbl.create 4; tokens = Hashtbl.create 4; issued = ref 0 } in
          let routes =
            { R.zone
            ; transactions = Oidc_login_transaction.create ()
            ; google = None
            ; github = Some client
            ; get = github_get github
            ; post = github_post github
            ; now = (fun () -> start_instant)
            ; draw
            }
          in
          f
            { router =
                Server_login_http.add_routes
                  routes
                  (Http.Router.create ())
            ; routes
            ; github
            ; base
            ; env
            ; sw
            })))
;;

(* ---- a login, as a browser does it ---- *)

let start t ?(headers = [ "Origin", same_origin ]) browser fields =
  send
    browser
    t.router
    ~meth:"POST"
    ~path:"/auth/github/start"
    ~headers:(("Content-Type", "application/x-www-form-urlencoded") :: headers)
    ~body:(Login_transport.form fields)
;;

let param url name =
  match Uri.get_query_param (Uri.of_string url) name with
  | Some value -> value
  | None -> Alcotest.failf "the authorization URL %s has no %s" url name
;;

(* GitHub signs [user_id] in and sends the browser back with a code. *)
let sign_in ?(fields = []) t browser ~user_id =
  let started = start t browser fields in
  Alcotest.(check int) ("started: " ^ started.body) 303 started.status;
  let url = one "location" started in
  incr t.github.issued;
  let code = Printf.sprintf "github-code-%d" !(t.github.issued) in
  Hashtbl.replace t.github.grants code (param url "code_challenge", user_id);
  send
    browser
    t.router
    ~meth:"GET"
    ~path:("/auth/github/callback?" ^ Login_transport.form [ "state", param url "state"; "code", code ])
;;

let csrf_of t browser =
  let reply = send browser t.router ~meth:"GET" ~path:"/auth/session" in
  Alcotest.(check int) ("session read: " ^ reply.body) 200 reply.status;
  match member "csrf_token" reply with
  | Some (`String token) -> token
  | _ -> Alcotest.failf "no csrf_token in %S" reply.body
;;

let user_of t browser =
  let reply = send browser t.router ~meth:"GET" ~path:"/auth/session" in
  match member "user_id" reply with
  | Some (`String id) -> get_ok (User_id.of_string id)
  | _ -> Alcotest.failf "no user_id in %S" reply.body
;;

(* The accounts and Runtimes of a person, as {!Masc.Auth_preview.provider_accounts}
   writes them for the MCP tool that lists them. *)
let provider_accounts_of t user_id =
  let state = (Authz_zone.snapshot t.routes.R.zone).Authz_zone.state in
  let namespace =
    match Authz_principal_state.find_membership state.Authz_state.principals user_id with
    | Some membership -> membership.Authz_principal_state.account_home_namespace
    | None -> Alcotest.fail "the person has no membership"
  in
  let config = Result.to_option (Masc.Server_runtime_setup_actions.config ~base_path:t.base) in
  let { R.status; headers = _; body; refusal = _ } =
    Masc.Auth_preview.provider_accounts ~base_path:t.base ~config state
      { Masc.Auth_preview.user_id; namespace }
  in
  R.status_code status, body
;;

(* The list of a person's Keepers as the route writes it, with the engine
   name the log drew for each Keeper. *)
let listed_keepers t user_id rows =
  let engine_names =
    match Authz_zone.read t.routes.R.zone with
    | Error (_ : Authz_zone.uncertain) -> Alcotest.fail "the zone is unreadable"
    | Ok trusted ->
      Authz_keeper_state.owned_by
        (trusted :> Authz_zone.snapshot).Authz_zone.state.Authz_state.keepers
        user_id
  in
  let row (keeper, runtime) =
    match
      List.find_opt
        (fun (keeper_id, (_ : Authz_keeper_state.keeper)) ->
           String.equal (Keeper_id.to_string keeper_id) keeper)
        engine_names
    with
    | None -> Alcotest.failf "the person owns no Keeper %s" keeper
    | Some (_, found) ->
      `Assoc
        [ "keeper_id", `String keeper
        ; "engine_name", `String (Engine_name.to_string found.Authz_keeper_state.engine_name)
        ; ( "runtime_id"
          , match runtime with
            | None -> `Null
            | Some runtime -> `String runtime )
        ; "readers", `String (Authz_keeper_event.readers_to_string found.Authz_keeper_state.readers)
        ]
  in
  Yojson.Safe.to_string (`Assoc [ "keepers", `List (List.map row rows) ])
;;

let check_owner_bound_read ~router ~browser ~user_id ~path ~rows_field =
  let get ?(headers = []) () = send ~headers browser router ~meth:"GET" ~path in
  let header value = "X-MASC-Expected-User-Id", value in
  let owner = header (User_id.to_string user_id) in
  let legacy = get () in
  let confirmed = get ~headers:[ owner ] () in
  Alcotest.(check (pair int string)) "matching owner reads the same list"
    (200, legacy.body)
    (confirmed.status, confirmed.body);
  List.iter
    (fun headers ->
      let refused = get ~headers () in
      Alcotest.(check int) "a missing match refuses the read" 403 refused.status;
      Alcotest.(check bool) "the refusal has no list rows" true
        (Option.is_none (member rows_field refused)))
    [ [ header "another-user" ]; [ header "" ]; [ owner; owner ] ]
;;

let registration_of reply =
  Alcotest.(check int) ("registered: " ^ reply.body) 200 reply.status;
  match member "registration_id" reply with
  | Some (`String id) -> id
  | _ -> Alcotest.failf "no registration_id in %S" reply.body
;;

let register t browser ~csrf body =
  send
    browser
    t.router
    ~meth:"POST"
    ~path:"/api/v1/auth/allowlist"
    ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
    ~body
;;

(* What a who-am-I answer says, in one line. *)
let whoami_line (reply : reply) =
  let text name =
    match member name reply with
    | Some (`String value) -> value
    | Some (`Assoc fields) ->
      (match List.assoc_opt "kind" fields with
       | Some (`String kind) -> kind
       | _ -> Alcotest.failf "no kind in %S" reply.body)
    | _ -> Alcotest.failf "no %s in %S" name reply.body
  in
  match reply.status with
  | 200 -> Printf.sprintf "200 %s %s by %s" (text "role") (text "principal") (text "binding")
  | status -> Printf.sprintf "%d %s" status (text "error")
;;

let whoami router browser ?(headers = []) () =
  whoami_line (send browser router ~meth:"GET" ~path:"/api/v1/auth/whoami" ~headers)
;;

(* The localhost preview (plan, preview scope P3) as a browser uses it: the
   pages, a GitHub login from the invitation, who-am-I, and the sign-out. *)
(* A provider a person may connect and one they may not (plan L2a). *)
let declared_toml =
  {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5", accounts = ["claude_code"] }]

[runtime.orders.agy-only]
steps = [{ service = "antigravity", model = "agy-only" }]

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[providers.agy]
display-name = "Antigravity"
protocol = "acp"
driver = "antigravity"
command = "agy"
args = ["acp"]

[providers.local]
display-name = "Local server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000

[runtime.services.antigravity.models.agy-only]
max-context = 200000
|}
;;

(* The workspace of [t] declares the providers of [toml]. *)
let declare_providers ?(toml = declared_toml) t =
  let config = Filename.concat (Common.masc_dir_from_base_path ~base_path:t.base) "config" in
  Fs_compat.mkdir_p config;
  Out_channel.with_open_bin
    (Filename.concat config Config_dir_resolver.runtime_toml_filename)
    (fun out -> output_string out toml)
;;

let asks_for model = { Authz_runtime_event.model; effort = None; thinking = None }

(* An account [login_id] of the person whose login of [integration] left its
   receipt, as the connect route leaves it, with a Runtime of each of
   [models] on it (plan L2b). The id of a login has the shape of a generated
   token. *)
let connect t ~user_id ~login_id ~integration models =
  let account = get_ok (Provider_account_id.of_string login_id) in
  let integration_id = get_ok (Integration_id.of_string integration) in
  (match
     Authz_provider_account.link t.routes.R.zone ~user_id ~provider_account_id:account ~integration_id
   with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
  (match
     Runtime_setup_login_receipt.save
       ~workspace:t.base
       ~actor:(Runtime_setup_login_session.Person (User_id.to_string user_id))
       { Runtime_setup_login_receipt.login_id
       ; integration_id = integration
       ; account = Runtime_setup_login_receipt.Linked
       ; status = Runtime_setup_login_receipt.Complete Runtime_setup_login_client.Authenticated
       }
   with
   | Ok () -> ()
   | Error (Runtime_setup_login_receipt.Not_found | Runtime_setup_login_receipt.Unavailable) ->
     Alcotest.fail "the login receipt was not saved");
  List.iter
    (fun model ->
      match
        Authz_runtime.make
          t.routes.R.zone
          ~user_id
          ~provider_account_id:account
          ~runtime_id:(get_ok (Runtime_id.of_string (login_id ^ "." ^ model)))
          ~asked:(asks_for model)
          ~self_effects:Effect.(Set.of_list [ Invoke_model; Use_tool ])
          ~draw:(fun () -> "grant-" ^ login_id ^ "-" ^ model)
      with
      | Ok (_ : Grant_id.t) -> ()
      | Error error -> Alcotest.fail (Authz_write.error_detail error))
    models
;;

(* The MCP endpoint of a person on unified POST /mcp (plan S1b-1a): an MCP
   client posts JSON-RPC messages with the person's PAT and gets one JSON
   answer for each. Auth_gate judges the credential on every request, so a
   revoked PAT is refused on the next request; stateful initialize during
   startup issues and binds an Mcp-Session-Id owned by that principal so the
   client can carry the session across engine readiness, while per-request
   2026-07-28 calls issue no session id. A browser session acts there under
   the rules of every route that changes something: the same origin and the
   CSRF token. *)
let mcp_headers = [ "Content-Type", "application/json"; "Accept", "application/json, text/event-stream" ]

let mcp ?(headers = []) browser router body =
  send browser router ~meth:"POST" ~path:Server_person_mcp.path ~headers:(mcp_headers @ headers) ~body
;;

let rpc ?(params = `Assoc []) ~id method_ =
  Yojson.Safe.to_string
    (`Assoc [ "jsonrpc", `String "2.0"; "id", `Int id; "method", `String method_; "params", params ])
;;

(* The member at [path] of the JSON answer, [`Null] where there is none. *)
let at path (reply : reply) =
  List.fold_left
    (fun json name ->
      match json with
      | `Assoc fields -> Option.value ~default:`Null (List.assoc_opt name fields)
      | _ -> `Null)
    (Yojson.Safe.from_string reply.body)
    path
;;

let error_code reply =
  match at [ "error"; "code" ] reply with
  | `Int code -> code
  | _ -> Alcotest.failf "no error code in %S" reply.body
;;

let wire = Masc.Mcp_error_code.to_wire_code

(* The id and the token of a PAT of the person of [browser] on every Runtime,
   with these effects. *)
let issue_pat router browser ~csrf effects =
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
  match member "pat_id" issued, member "token" issued with
  | Some (`String pat_id), Some (`String token) -> pat_id, token
  | _ -> Alcotest.failf "no PAT in %S" issued.body
;;

let pat_with router browser ~csrf effects = snd (issue_pat router browser ~csrf effects)

(* [f] with the zone of [t] published, as the server publishes it before it
   serves. A streamed answer judges its request again on that zone. *)
let with_zone_published (t : installation) f =
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Multi_account
       { zone = t.routes.R.zone
       ; base_path = t.base
       ; now = (fun () -> Ptime.to_float_s (t.routes.R.now ()))
       })
    f
;;

let with_unified_router ~t ~sw ?state f =
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Masc.Server_startup_state.snapshot () in
  let access =
    Runtime_account_access.Multi_account
      { zone = t.routes.R.zone
      ; base_path = t.base
      ; now = (fun () -> Ptime.to_float_s (t.routes.R.now ()))
      }
  in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Masc.Server_startup_state.For_testing.restore previous_startup)
    (fun () ->
      (match state with
       | None ->
         Server_auth.clear_server_state ();
         Masc.Server_startup_state.reset ()
       | Some st ->
         Server_auth.publish_server_state st;
         Masc.Server_startup_state.For_testing.restore
           { previous_startup with
             state_ready = true
           ; phase = Masc.Server_startup_state.Ready
           });
      Runtime_account_access.For_testing.with_published access (fun () ->
        let router =
          Server_routes_http.make_routes
            ~port:0
            ~host:""
            ~sw
            ~clock:(Eio.Stdenv.clock t.env)
          |> Server_route.get
               Server_route.Always_public
               Server_health_paths.health
               (Server_routes_http_runtime.multi_account_health_handler
                  ~base_path:t.base
                  ~login:t.routes)
          |> Server_login_http.add_routes t.routes
          |> Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
               ~observer_cursor:
                 (Server_account_dashboard_bridge.observer_cursor
                    ~engine_state:(fun () -> state))
          |> Server_account_dashboard_bridge.add_routes
               ~sw
               ~clock:(Eio.Stdenv.clock t.env)
               ~login:t.routes
               ~engine_state:(fun () -> state)
        in
        f router))
;;

let send_async ~clock browser router ~meth ~path ?(headers = []) ?(body = "") () =
  let headers = headers @ cookie_headers browser in
  let output, drain = open_exchange ~authority router ~meth ~path ~headers ~body in
  Eio.Time.with_timeout_exn clock 5.0 (fun () ->
    let rec loop () =
      if not (drain ()) then (
        Eio.Fiber.yield ();
        loop ())
    in
    loop ());
  let reply = parse (Buffer.contents output) in
  keep browser reply;
  reply
;;
