(* The login routes over the server's HTTP/1 router (plan C3-8c): a browser's
   requests go in as bytes to a router that holds the routes of
   Server_login_http over a zone on real files, and the bytes that come back
   are read as a browser reads them. The test plays GitHub through the
   transport functions of the routes, so nothing leaves the process. What the
   routes decide is tested in test_login_routes and test_login_allowlist_routes;
   this suite is about what reaches them and what they write. *)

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

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
    Sys.remove path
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

(* What a page lets a person do about a GitHub login, read from the page as
   a browser parses it. *)
let login_of page = Account_page_reading.login ~start:"/auth/github/start" page

(* Where a login started from [page] comes back to: the value of each
   return_to field, read from the page as a browser parses it. *)
let return_to_of page =
  Markup_document.parse_html page
  |> Markup_document.elements_named "input"
  |> List.filter_map (fun input ->
    match Markup_document.attribute "name" input with
    | Some "return_to" -> Markup_document.attribute "value" input
    | Some _ | None -> None)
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

let written_cookies reply = List.sort String.compare (List.map (fun line -> fst (cookie_of line)) (all "set-cookie" reply))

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
        remove_tree root)
      (fun () ->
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

(* ---- the cases ---- *)

let a_browser_signs_in_acts_and_signs_out () =
  with_installation (fun t ->
    let admin = fresh_browser () in
    let started = start t admin [ "invite", admin_token; "return_to", "/keepers" ] in
    Alcotest.(check (list string)) "the start writes the transaction" [ Q.transaction_cookie ] (written_cookies started);
    Alcotest.(check bool) "to GitHub" true (String.starts_with ~prefix:Github_oauth.authorize_url (one "location" started));
    let url = one "location" started in
    Hashtbl.replace t.github.grants "github-code-0" (param url "code_challenge", 583231);
    let back =
      send
        admin
        t.router
        ~meth:"GET"
        ~path:("/auth/github/callback?" ^ Login_transport.form [ "state", param url "state"; "code", "github-code-0" ])
    in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    Alcotest.(check (list string))
      "the callback writes two cookies"
      (List.sort String.compare [ Q.session_cookie; Q.transaction_cookie ])
      (written_cookies back);
    Alcotest.(check (list string)) "the browser keeps the session" [ Q.session_cookie ] (List.map fst admin.cookies);
    Alcotest.(check bool) "the page moves on to return_to" true (contains ~sub:"/keepers" back.body);
    Alcotest.(check string) "the length is the body's" (string_of_int (String.length back.body)) (one "content-length" back);
    let csrf = csrf_of t admin in
    let (_ : string) = registration_of (register t admin ~csrf {|{"provider":"github","user_id":7}|}) in
    let a_member = fresh_browser () in
    Alcotest.(check int) "the registered identity joins" 200 (sign_in t a_member ~user_id:7).status;
    let other = registration_of (register t admin ~csrf {|{"provider":"github","user_id":8}|}) in
    let removed =
      send admin t.router ~meth:"DELETE" ~path:("/api/v1/auth/allowlist/" ^ other) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("removed: " ^ removed.body) 204 removed.status;
    Alcotest.(check int) "the removed identity does not join" 403 (sign_in t (fresh_browser ()) ~user_id:8).status;
    (* A list is a read as a browser sends one from this origin: no Origin
       header and no CSRF token. *)
    let listed path name =
      let reply = send admin t.router ~meth:"GET" ~path in
      Alcotest.(check int) (path ^ ": " ^ reply.body) 200 reply.status;
      match member name reply with
      | Some (`List items) -> List.length items
      | _ -> Alcotest.failf "%s: no %s in %S" path name reply.body
    in
    Alcotest.(check int) "the spent and the removed entry" 2 (listed "/api/v1/auth/allowlist" "registrations");
    Alcotest.(check int) "the first Admin's invitation" 1 (listed "/api/v1/auth/invites" "invites");
    Alcotest.(check int) "the Admin and the Member" 2 (listed "/api/v1/auth/members" "members");
    Alcotest.(check int) "no permission sets yet" 0 (listed "/api/v1/auth/permission-sets" "permission_sets");
    (* What one person may do, as an Admin reads it. *)
    let member_id =
      let reply = send admin t.router ~meth:"GET" ~path:"/api/v1/auth/members" in
      let is_member item = Yojson.Safe.Util.member "role" item = `String "member" in
      match member "members" reply with
      | Some (`List items) ->
        (match List.find_opt is_member items with
         | Some item -> Yojson.Safe.Util.(to_string (member "user_id" item))
         | None -> Alcotest.failf "no Member in %S" reply.body)
      | _ -> Alcotest.failf "no members in %S" reply.body
    in
    let access ?(query = "") browser =
      send browser t.router ~meth:"GET" ~path:("/api/v1/auth/members/" ^ member_id ^ "/access" ^ query)
    in
    let read = access admin in
    Alcotest.(check int) ("access: " ^ read.body) 200 read.status;
    Alcotest.(check (option string))
      "the role"
      (Some "member")
      (Option.map Yojson.Safe.Util.to_string (member "role" read));
    Alcotest.(check (option bool)) "the Member acts" (Some true) (Option.map Yojson.Safe.Util.to_bool (member "acts" read));
    let held_permission name =
      match member "permissions" read with
      | Some (`List rows) ->
        (match List.find_opt (fun row -> Yojson.Safe.Util.member "name" row = `String name) rows with
         | Some row -> Yojson.Safe.Util.(to_bool (member "held" row))
         | None -> Alcotest.failf "no %s in %S" name read.body)
      | _ -> Alcotest.failf "no permissions in %S" read.body
    in
    Alcotest.(check bool) "a Member reads state" true (held_permission "CanReadState");
    Alcotest.(check bool) "a Member does not administer" false (held_permission "CanAdmin");
    let tools_of name =
      match member "permissions" read with
      | Some (`List rows) ->
        (match List.find_opt (fun row -> Yojson.Safe.Util.member "name" row = `String name) rows with
         | Some row -> Yojson.Safe.Util.(List.map to_string (to_list (member "tools" row)))
         | None -> Alcotest.failf "no %s in %S" name read.body)
      | _ -> Alcotest.failf "no permissions in %S" read.body
    in
    Alcotest.(check bool) "the status tool needs the read" true (List.mem "masc_status" (tools_of "CanReadState"));
    Alcotest.(check bool) "stopping a Keeper is not a read" false (List.mem "masc_keeper_down" (tools_of "CanReadState"));
    (match member "permissions" read with
     | Some (`List rows) ->
       Alcotest.(check int) "every permission is listed" (List.length Masc_domain.all_of_permission) (List.length rows)
     | _ -> Alcotest.failf "no permissions in %S" read.body);
    Alcotest.(check bool) "no tool asked, no tool answered" true (Option.is_none (member "tool" read));
    Alcotest.(check bool)
      "unattached Member has null permission_set"
      true
      (member "permission_set" read = Some `Null);
    let tool_answer name =
      let reply = access admin ~query:("?tool=" ^ name) in
      Alcotest.(check int) (name ^ ": " ^ reply.body) 200 reply.status;
      match member "tool" reply with
      | Some tool -> Yojson.Safe.Util.(to_string (member "answer" tool))
      | None -> Alcotest.failf "no tool in %S" reply.body
    in
    Alcotest.(check string) "a Member reads the status" "allowed" (tool_answer "masc_status");
    Alcotest.(check string) "a Member does not stop a Keeper" "outside_role" (tool_answer "masc_keeper_down");
    Alcotest.(check string) "a tool the catalog does not hold" "unregistered" (tool_answer "no_such_tool_for_access");
    Alcotest.(check int) "a Member reads no one's access" 403 (access a_member).status;
    Alcotest.(check int) "no session reads no access" 401 (access (fresh_browser ())).status;
    Alcotest.(check int)
      "an id no one has"
      404
      (send admin t.router ~meth:"GET" ~path:"/api/v1/auth/members/user-nobody/access").status;
    Alcotest.(check int)
      "a path past access"
      404
      (send admin t.router ~meth:"GET" ~path:("/api/v1/auth/members/" ^ member_id ^ "/access/more")).status;
    List.iter
      (fun path ->
        Alcotest.(check int) (path ^ " for a Member") 403 (send a_member t.router ~meth:"GET" ~path).status;
        Alcotest.(check int) (path ^ " with no session") 401 (send (fresh_browser ()) t.router ~meth:"GET" ~path).status;
        Alcotest.(check int)
          (path ^ " from another origin")
          403
          (send admin t.router ~meth:"GET" ~path ~headers:(changing ~origin:(Some "https://elsewhere.example") ())).status)
      [ "/api/v1/auth/allowlist"
      ; "/api/v1/auth/invites"
      ; "/api/v1/auth/members"
      ; "/api/v1/auth/changes"
      ; "/api/v1/auth/permission-sets"
      ];
    (* Permission-set CRUD and member attach/detach over HTTP. *)
    let created_ps =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:"/api/v1/auth/permission-sets"
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:{|{"name":"read only","permissions":["CanReadState"],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
    in
    Alcotest.(check int) ("created ps: " ^ created_ps.body) 200 created_ps.status;
    let ps_id =
      match member "permission_set_id" created_ps with
      | Some (`String id) -> id
      | _ -> Alcotest.failf "no permission_set_id in %S" created_ps.body
    in
    Alcotest.(check int) "one permission set" 1 (listed "/api/v1/auth/permission-sets" "permission_sets");
    Alcotest.(check int)
      "revise permission set"
      204
      (send
         admin
         t.router
         ~meth:"PUT"
         ~path:("/api/v1/auth/permission-sets/" ^ ps_id)
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:{|{"name":"read only v2","permissions":["CanReadState"],"scope":{"runtimes":"all","allowed_effects":"all"}}|})
        .status;
    Alcotest.(check int)
      "nested permission set PUT path is 404"
      404
      (send
         admin
         t.router
         ~meth:"PUT"
         ~path:("/api/v1/auth/permission-sets/" ^ ps_id ^ "/extra")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:"{}")
        .status;
    Alcotest.(check int)
      "attach permission set to Member"
      204
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/permission-set")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:(Printf.sprintf {|{"permission_set_id":%S}|} ps_id))
        .status;
    (* L3 view API reflects attached permission set and tool narrowing. *)
    let held_in reply name =
      match member "permissions" reply with
      | Some (`List rows) ->
        (match List.find_opt (fun row -> Yojson.Safe.Util.member "name" row = `String name) rows with
         | Some row -> Yojson.Safe.Util.(to_bool (member "held" row))
         | None -> Alcotest.failf "no %s in %S" name reply.body)
      | _ -> Alcotest.failf "no permissions in %S" reply.body
    in
    let narrowed_access = access admin ~query:"?tool=masc_add_task" in
    Alcotest.(check int) ("narrowed access: " ^ narrowed_access.body) 200 narrowed_access.status;
    Alcotest.(check bool) "narrowed Member keeps CanReadState" true (held_in narrowed_access "CanReadState");
    Alcotest.(check bool) "narrowed Member loses CanAddTask" false (held_in narrowed_access "CanAddTask");
    (match member "permission_set" narrowed_access with
     | Some ps_json ->
       Alcotest.(check string) "attached set id" ps_id Yojson.Safe.Util.(to_string (member "permission_set_id" ps_json));
       Alcotest.(check string) "attached set name" "read only v2" Yojson.Safe.Util.(to_string (member "name" ps_json));
       Alcotest.(check bool) "applied on Member" true Yojson.Safe.Util.(to_bool (member "applied" ps_json));
       let cut = Yojson.Safe.Util.(List.map to_string (to_list (member "narrowed_permissions" ps_json))) in
       Alcotest.(check bool) "CanAddTask listed as narrowed" true (List.mem "CanAddTask" cut);
       Alcotest.(check bool) "CanReadState not narrowed" false (List.mem "CanReadState" cut)
     | None -> Alcotest.failf "missing permission_set in %S" narrowed_access.body);
    (match member "tool" narrowed_access with
     | Some tool_json ->
       Alcotest.(check string)
         "tool answer is outside_permission_set"
         "outside_permission_set"
         Yojson.Safe.Util.(to_string (member "answer" tool_json));
       Alcotest.(check string)
         "tool permission is CanAddTask"
         "CanAddTask"
         Yojson.Safe.Util.(to_string (member "permission" tool_json));
       Alcotest.(check string)
         "tool names permission_set_name"
         "read only v2"
         Yojson.Safe.Util.(to_string (member "permission_set_name" tool_json))
     | None -> Alcotest.failf "missing tool in %S" narrowed_access.body);
    Alcotest.(check string) "narrowed Member still reads masc_status" "allowed" (tool_answer "masc_status");
    (* Promoting Member to Admin keeps set attached with applied=false; revoking restores narrowing. *)
    Alcotest.(check int)
      "grant-admin to narrowed Member"
      200
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/grant-admin")
         ~headers:(changing ~csrf ()))
        .status;
    let promoted_access = access admin ~query:"?tool=masc_add_task" in
    Alcotest.(check int) ("promoted access: " ^ promoted_access.body) 200 promoted_access.status;
    Alcotest.(check bool) "promoted Admin holds CanAddTask" true (held_in promoted_access "CanAddTask");
    Alcotest.(check bool) "promoted Admin holds CanAdmin" true (held_in promoted_access "CanAdmin");
    (match member "permission_set" promoted_access with
     | Some ps_json ->
       Alcotest.(check bool) "dormant on Admin" false Yojson.Safe.Util.(to_bool (member "applied" ps_json));
       Alcotest.(check (list string))
         "no narrowed permissions on Admin"
         []
         Yojson.Safe.Util.(List.map to_string (to_list (member "narrowed_permissions" ps_json)))
     | None -> Alcotest.failf "missing permission_set on promoted Admin in %S" promoted_access.body);
    Alcotest.(check string) "promoted Admin allowed masc_add_task" "allowed" (tool_answer "masc_add_task");
    Alcotest.(check int)
      "revoke-admin restores Member role"
      200
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/revoke-admin")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
         ~body:{|{"cause":"operational"}|})
        .status;
    let demoted_access = access admin ~query:"?tool=masc_add_task" in
    Alcotest.(check int) ("demoted access: " ^ demoted_access.body) 200 demoted_access.status;
    Alcotest.(check bool) "demoted Member loses CanAddTask again" false (held_in demoted_access "CanAddTask");
    (match member "permission_set" demoted_access with
     | Some ps_json ->
       Alcotest.(check bool) "re-applied after revoke-admin" true Yojson.Safe.Util.(to_bool (member "applied" ps_json))
     | None -> Alcotest.failf "missing permission_set on demoted Member in %S" demoted_access.body);
    Alcotest.(check string)
      "demoted Member refused masc_add_task again"
      "outside_permission_set"
      (tool_answer "masc_add_task");
    Alcotest.(check int)
      "held permission set refuses delete with 409"
      409
      (send admin t.router ~meth:"DELETE" ~path:("/api/v1/auth/permission-sets/" ^ ps_id) ~headers:(changing ~csrf ()))
        .status;
    Alcotest.(check int)
      "detach permission set from Member"
      204
      (send
         admin
         t.router
         ~meth:"DELETE"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/permission-set")
         ~headers:(changing ~csrf ()))
        .status;
    Alcotest.(check int)
      "delete unheld permission set"
      204
      (send admin t.router ~meth:"DELETE" ~path:("/api/v1/auth/permission-sets/" ^ ps_id) ~headers:(changing ~csrf ()))
        .status;
    Alcotest.(check int) "permission sets empty again" 0 (listed "/api/v1/auth/permission-sets" "permission_sets");
    Alcotest.(check int)
      "a path that only starts like a list"
      404
      (send admin t.router ~meth:"GET" ~path:"/api/v1/auth/membersX").status;
    let old = { cookies = admin.cookies } in
    let out = send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ()) in
    Alcotest.(check int) ("signed out: " ^ out.body) 204 out.status;
    Alcotest.(check (list string)) "the cookie is cleared" [] (List.map fst admin.cookies);
    Alcotest.(check int)
      "the old cookie does not act"
      401
      (send old t.router ~meth:"GET" ~path:"/auth/session").status)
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

(* The provider that a who-am-I answer names for the person, if it names one. *)
let whoami_provider router browser ?(headers = []) () =
  let reply = send browser router ~meth:"GET" ~path:"/api/v1/auth/whoami" ~headers in
  match member "identity_provider" reply with
  | Some (`String provider) -> Some provider
  | None -> None
  | Some _ -> Alcotest.failf "identity_provider is not a string in %S" reply.body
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

(* The workspace of [t] declares the providers of [declared_toml]. *)
let declare_providers ?(toml = declared_toml) t =
  let config = Filename.concat (Common.masc_dir_from_base_path ~base_path:t.base) "config" in
  Fs_compat.mkdir_p config;
  Out_channel.with_open_bin
    (Filename.concat config Config_dir_resolver.runtime_toml_filename)
    (fun out -> output_string out toml)
;;

(* The workspace of [t] declares [toml], and its integrations offer and
   withhold what [expected] says: by provider, the models a person is offered
   and the ones whose declaration an official client cannot carry. *)
let check_integrations t ~toml expected =
  declare_providers t ~toml;
  let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
    ~observer_cursor:no_observer_position t.router in
  let admin = fresh_browser () in
  Alcotest.(check int)
    "the Admin joins" 200
    (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
  let reply = send admin router ~meth:"GET" ~path:Masc.Server_person_integrations.path in
  Alcotest.(check int) ("integrations: " ^ reply.body) 200 reply.status;
  let open Yojson.Safe.Util in
  let rows = Yojson.Safe.from_string reply.body |> member "integrations" |> to_list in
  let read id field =
    List.find (fun row -> member "integration_id" row = `String id) rows
    |> member field |> to_list
  in
  let check_models id expected =
    Alcotest.(check (list string)) id expected (List.map to_string (read id "models"))
  in
  let check_refusals id expected =
    let rows = read id "withheld" in
    Alcotest.(check (list (pair string string)))
      id
      (List.map (fun model -> model, "runtime_declaration_invalid") expected |> List.sort compare)
      (List.map (fun row -> (member "model" row |> to_string), (member "reason" row |> to_string)) rows
       |> List.sort compare)
  in
  List.iter
    (fun (id, models, refused) ->
      check_models id models;
      check_refusals id refused)
    expected
;;

(* [claude_code] withholds a model that declares an Anthropic thinking control,
   which an official client does not carry. [claude_uninstalled] names a command
   this host does not have and still offers its model: the declaration check
   does not look up the client executable, and a claude-code provider needs
   only its command. *)
let subscription_models_pass_execution_declarations () =
  with_installation (fun t ->
    check_integrations t ~toml:(declared_toml ^ {|
[runtime.orders.uninstalled]
steps = [{ service = "claude-code", model = "claude-tool-model", accounts = ["claude_uninstalled"] }]

[runtime.orders.thinking-policy]
steps = [{ service = "claude-code", model = "claude-thinking-policy", accounts = ["claude_code"] }]

[providers.claude_uninstalled]
display-name = "Uninstalled Claude"
protocol = "claude-code"
command = "deliberately-uninstalled-claude"

[runtime.services.claude-code.models.claude-tool-model]
max-context = 200000

[runtime.services.claude-code.models.claude-thinking-policy]
max-context = 200000

[runtime.services.claude-code.models.claude-thinking-policy.capabilities]
anthropic-thinking-control = "always_adaptive"
|})
      [ "claude_code", [ "claude-sonnet-5" ], [ "claude-thinking-policy" ]
      ; "claude_uninstalled", [ "claude-tool-model" ], []
      ])
;;

(* Only a binding table can ask an official client to suppress parallel tool
   calls: a step that asks is refused when the file is read. *)
let a_client_binding_that_suppresses_parallel_calls_is_withheld () =
  with_installation (fun t ->
    check_integrations t ~toml:(declared_toml ^ {|
[models.claude-tool-model]
api-name = "claude-tool-model"
max-context = 200000
tools-support = true

[claude_code.claude-tool-model]
disable-parallel-tool-use = true
|})
      [ "claude_code", [ "claude-sonnet-5" ], [ "claude-tool-model" ] ])
;;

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
          ~self_effects:Effect.(Set.of_list [ Invoke_model; Use_tool ])
          ~draw:(fun () -> "grant-" ^ login_id ^ "-" ^ model)
      with
      | Ok (_ : Grant_id.t) -> ()
      | Error error -> Alcotest.fail (Authz_runtime.error_detail error))
    models
;;

(* The receipt of [login_id] made readable by others, which the server
   refuses to read (test_runtime_setup_login_receipt.ml finds it the same
   way). *)
let spoil_receipt login_id =
  match Env_config_core.default_base_path_record_path_opt () with
  | None -> Alcotest.fail "no private registry root"
  | Some record ->
    Unix.chmod
      (Filename.concat (Filename.dirname record) ("credentials/setup-logins/" ^ login_id ^ ".json"))
      0o644
;;

let the_preview_follows_a_login () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    let home = send admin router ~meth:"GET" ~path:"/" in
    Alcotest.(check int) "the home page" 200 home.status;
    Alcotest.(check bool)
      "a form may go to GitHub"
      true
      (contains ~sub:"form-action 'self' https://github.com" (one "content-security-policy" home));
    (* The policy lets a browser apply one sheet, the one the page wrote under
       the nonce of that policy. Under another nonce the browser applies no
       style at all. *)
    (match split_once ~on:"style-src 'nonce-" (one "content-security-policy" home) with
     | None -> Alcotest.fail "the policy of the home page names no style sheet"
     | Some (_, rest) ->
       let nonce =
         match split_once ~on:"'" rest with
         | Some (nonce, _) -> nonce
         | None -> Alcotest.fail "the style source of the policy does not end"
       in
       Alcotest.(check bool)
         "the sheet of the page is under the nonce of its policy"
         true
         (contains ~sub:(Printf.sprintf {|<style nonce="%s">|} nonce) home.body));
    (* A browser sends "Origin: null" with a form POST from a no-referrer page. *)
    Alcotest.(check string) "the form posts with its origin" "same-origin" (one "referrer-policy" home);
    let invitation = send admin router ~meth:"GET" ~path:"/accounts/invite" in
    Alcotest.(check int) "the invitation page" 200 invitation.status;
    List.iter
      (fun (path, answer) ->
        Alcotest.(check (list string))
          (path ^ " preserves nonce-protected HTML end to end")
          [ "no-store, no-transform" ] (all "cache-control" answer))
      [ "/", home; "/accounts/invite", invitation ];
    (* On each page a person can press the one submit button of the form that
       posts to the start route. *)
    Alcotest.check
      Account_page_reading.outcome
      "the home page starts a GitHub login"
      (Ok Account_page_reading.Open)
      (login_of home.body);
    Alcotest.check
      Account_page_reading.outcome
      "the invitation page starts one"
      (Ok Account_page_reading.Open)
      (login_of invitation.body);
    (* A login started from either page comes back to the console, and the
       script of the home page sends a signed-in browser to the same place:
       the address the form returns to (test_auth_preview_session.js). *)
    Alcotest.(check (list string))
      "a login from the home page comes back to the console"
      [ Account_page.console_path ]
      (return_to_of home.body);
    Alcotest.(check (list string))
      "a login from the invitation page comes back to the console"
      [ Account_page.console_path ]
      (return_to_of invitation.body);
    (* The sign-out the home page offers when the console cannot be opened
       sends the token in the header the logout route reads. *)
    Alcotest.(check bool)
      "the sign-out of the home page sends the CSRF header"
      true
      (contains
         ~sub:(Printf.sprintf {|headers: { "%s": token }|} Authz_browser_request.csrf_header)
         home.body);
    (* A server with no GitHub login client serves the same pages, and the
       button of the login cannot be pressed. *)
    (let no_github =
       Server_login_http.add_person_routes
         { t.routes with Login_routes.github = None }
         ~sw:t.sw
         ~env:t.env
         ~base_path:t.base
         ~observer_cursor:no_observer_position
         (Http.Router.create ())
     in
     List.iter
       (fun path ->
         let page = send (fresh_browser ()) no_github ~meth:"GET" ~path in
         Alcotest.(check int) ("with no GitHub client, " ^ path) 200 page.status;
         (* The same button, disabled, and the page says why: the button
            names its description, which is on the page and holds text. *)
         Alcotest.check
           Account_page_reading.outcome
           ("the login is closed and the page says why on " ^ path)
           (Ok Account_page_reading.Closed)
           (login_of page.body))
       [ "/"; "/accounts/invite" ]);
    (* On the computer of the server, with no GitHub or Google login, the home
       page sends the person to masc dashboard and has no login form to press. *)
    (let local =
       Masc.Auth_preview.home_page
         ~local_operator:true
         ~google:false
         ~nonce:(Csp_nonce.draw ())
         ~github:false
         ()
     in
     Alcotest.check
       Account_page_reading.outcome
       "no GitHub form beside the local operator's path"
       (Error Account_page_reading.No_form)
       (login_of local.Login_routes.body);
     Alcotest.(check bool)
       "the home page names the command"
       true
       (contains ~sub:"<code>masc dashboard</code>" local.Login_routes.body));
    (* The page of a sign-in link is served to anyone; a link is issued only
       to a request from this computer, which this one is not. *)
    Alcotest.(check int)
      "the page of a sign-in link"
      200
      (send (fresh_browser ()) router ~meth:"GET" ~path:Login_routes.local_link_page_path).status;
    (* The link names its dashboard page in the query (RFC
       setup-ends-at-the-patchbay-without-a-default-keeper 2.5). No query is
       the home page. A value no page has, or two values, get the 400 page:
       no sign-in script, so a link cannot send a signed-in browser to an
       address it names. *)
    List.iter
      (fun (query, page) ->
         let answer =
           send (fresh_browser ()) router ~meth:"GET"
             ~path:(Login_routes.local_link_page_path ^ query)
         in
         Alcotest.(check int) ("the page of a link with " ^ query) 200 answer.status;
         Alcotest.(check bool)
           (Printf.sprintf "a link with %s goes on to %s" query (Dashboard_page.name page))
           true
           (contains
              ~sub:
                (Printf.sprintf
                   "location.replace(%s)"
                   (Yojson.Safe.to_string (`String (Dashboard_page.path page))))
              answer.body))
      [ "", Dashboard_page.Home
      ; "?page=home", Dashboard_page.Home
      ; "?page=patchbay", Dashboard_page.Patchbay
      ];
    List.iter
      (fun query ->
         let answer =
           send (fresh_browser ()) router ~meth:"GET"
             ~path:(Login_routes.local_link_page_path ^ query)
         in
         Alcotest.(check int) ("no page for " ^ query) 400 answer.status;
         Alcotest.(check bool)
           ("no sign-in from " ^ query)
           false
           (contains ~sub:Login_routes.local_login_path answer.body))
      [ "?page=elsewhere"
      ; "?page=https%3A%2F%2Fexample.com"
      ; "?page=home&page=patchbay"
      ; "?page="
      ];
    Alcotest.(check string)
      "the link of masc dashboard --page patchbay"
      "/auth/local?page=patchbay#c"
      (Dashboard_page.link_path Dashboard_page.Patchbay ~code:"c");
    Alcotest.(check int)
      "no sign-in link for a peer off this computer"
      403
      (send
         ~headers:[ "Content-Type", "application/json" ]
         ~body:{|{"key":"x"}|}
         (fresh_browser ())
         router
         ~meth:"POST"
         ~path:Login_routes.local_login_links_path)
        .status;
    (* From this computer the route reads the body: a key this installation
       does not hold is the 404 of an absent key, where an unread body would
       be the 400 of a body that is not {"key"}. And / offers masc dashboard
       only where the local operator can sign in, which needs that key. *)
    (let from_this_computer ~meth ~path ~headers ~body =
       let output, drain =
         open_exchange ~peer_is_loopback:true ~authority router ~meth ~path ~headers ~body
       in
       ignore (drain () : bool);
       parse (Buffer.contents output)
     in
     Alcotest.(check int)
       "a link asked from this computer without a key"
       404
       (from_this_computer
          ~meth:"POST"
          ~path:Login_routes.local_login_links_path
          ~headers:[ "Content-Type", "application/json" ]
          ~body:{|{"key":"x"}|})
         .status;
     let home_here = from_this_computer ~meth:"GET" ~path:"/" ~headers:[] ~body:"" in
     Alcotest.(check bool)
       "no masc dashboard without a key"
       false
       (contains ~sub:"masc dashboard" home_here.body);
     Alcotest.check
       Account_page_reading.outcome
       "the GitHub login stays"
       (Ok Account_page_reading.Open)
       (login_of home_here.body));
    Alcotest.(check string)
      "nobody yet"
      ("401 " ^ Masc.Auth_gate.reason_to_string Masc.Auth_gate.Credential_required)
      (whoami router admin ());
    let back = sign_in t admin ~user_id:583231 ~fields:[ "invite", admin_token; "return_to", "/" ] in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    Alcotest.(check string) "the Admin" "200 admin human by session" (whoami router admin ());
    Alcotest.(check (option string))
      "the Admin joined with GitHub"
      (Some "github")
      (whoami_provider router admin ());
    let owned = send admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path in
    Alcotest.(check (pair int string))
      "owns no subscription yet"
      (200, {|{"provider_accounts":[],"runtimes":[]}|})
      (owned.status, owned.body);
    (* Plan D1: what the subscription routes write once a login and a call
       of the account pass, the list shows. *)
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
    let runtime_id = get_ok (Runtime_id.of_string "account-1.claude-sonnet-5-5") in
    (match
       Authz_runtime.make
         t.routes.R.zone
         ~user_id
         ~provider_account_id:account
         ~runtime_id
         ~self_effects:Effect.(Set.of_list [ Invoke_model; Use_tool ])
         ~draw:(fun () -> "grant-1")
     with
     | Ok grant -> Alcotest.(check string) "the Self grant" "grant-1" (Grant_id.to_string grant)
     | Error error -> Alcotest.fail (Authz_runtime.error_detail error));
    (* Plan L2b: three accounts whose logins left receipts, named so the log
       keeps them in this order. The login of the first was of Codex, which
       the workspace declared then and will not declare here. The receipt of
       the second is made unreadable on disk; the list still reads its
       integration from the log record. The third is Claude Code. *)
    let codex = String.make 64 'c' in
    let spoiled = String.make 64 'd' in
    let connected = String.make 64 'e' in
    connect t ~user_id ~login_id:codex ~integration:"codex" [ "gpt-5.5" ];
    connect t ~user_id ~login_id:spoiled ~integration:"claude_code" [ "claude-sonnet-5" ];
    spoil_receipt spoiled;
    connect t ~user_id ~login_id:connected ~integration:"claude_code" [ "claude-sonnet-5"; "claude-opus-9"; "agy-only" ];
    let accounts () =
      let reply = send admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path in
      reply.status, reply.body
    in
    let expected_user = "X-MASC-Expected-User-Id", User_id.to_string user_id in
    let selected =
      send ~headers:[ expected_user ] admin router ~meth:"GET"
        ~path:Masc.Auth_preview.provider_accounts_path
    in
    Alcotest.(check (pair int string)) "same expected person reads their accounts"
      (accounts ()) (selected.status, selected.body);
    let assert_refused headers =
      let refused = send ~headers admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path in
      Alcotest.(check int) "an unmatched expectation refuses the read" 403 refused.status;
      Alcotest.(check bool) "the refusal contains no provider accounts" true
        (Option.is_none (member "provider_accounts" refused))
    in
    assert_refused [ "X-MASC-Expected-User-Id", "another-user" ];
    assert_refused [ expected_user; expected_user ];
    let account id fact = Printf.sprintf {|{"provider_account_id":"%s","kind":"login",%s}|} id fact in
    let runtime account model fact =
      Printf.sprintf {|{"runtime_id":"%s.%s","provider_account_id":"%s",%s}|} account model account fact
    in
    let unread code = Printf.sprintf {|"model":null,"unread":"%s"|} code in
    let answer ~account_1_model ~codex_model ~spoiled_model connected_models =
      Printf.sprintf
        {|{"provider_accounts":[%s],"runtimes":[%s]}|}
        (String.concat
           ","
           [ account "account-1" {|"integration_id":"claude_code"|}
           ; account codex {|"integration_id":"codex"|}
           ; account spoiled {|"integration_id":"claude_code"|}
           ; account connected {|"integration_id":"claude_code"|}
           ])
        (String.concat
           ","
           (runtime "account-1" "claude-sonnet-5-5" account_1_model
            :: runtime codex "gpt-5.5" codex_model
            :: runtime spoiled "claude-sonnet-5" spoiled_model
            :: List.map (fun (model, fact) -> runtime connected model fact) connected_models))
    in
    (* This workspace has no runtime.toml yet. *)
    Alcotest.(check (pair int string))
      "owns the subscriptions and their Runtimes"
      ( 200
      , answer
          ~account_1_model:(unread "configuration_unavailable")
          ~codex_model:(unread "configuration_unavailable")
          ~spoiled_model:(unread "configuration_unavailable")
          (List.map
             (fun model -> model, unread "configuration_unavailable")
             [ "agy-only"; "claude-opus-9"; "claude-sonnet-5" ]) )
      (accounts ());
    (* Plan D1-5: the person makes a Keeper and gives it their Runtime. *)
    let csrf = csrf_of t admin in
    let keeper_post ?(csrf = Some csrf) path body =
      let reply =
        send
          admin
          router
          ~meth:"POST"
          ~path
          ~headers:(changing ?csrf () @ [ "Content-Type", "application/json" ])
          ~body
      in
      reply.status, reply.body
    in
    let keepers () =
      let reply = send admin router ~meth:"GET" ~path:Masc.Auth_preview_keeper.keepers_path in
      reply.status, reply.body
    in
    let made = Masc.Auth_preview_keeper.keepers_path in
    let assign = Masc.Auth_preview_keeper.assign_path in
    let check_reply label expected actual = Alcotest.(check (pair int string)) label expected actual in
    check_reply "owns no Keeper yet" (200, {|{"keepers":[]}|}) (keepers ());
    Alcotest.(check int)
      "a Keeper without the CSRF token stops at the gate"
      403
      (fst (keeper_post ~csrf:None made {|{"keeper_id":"keeper-1"}|}));
    check_reply
      "a name that is not a Keeper name"
      ( 400
      , {|{"error":"keeper_name must match [A-Za-z0-9._-]+ and must not be a reserved path component (. or ..)"}|}
      )
      (keeper_post made {|{"keeper_id":".."}|});
    check_reply
      "a Keeper"
      (200, {|{"keeper_id":"keeper-1","record":"made","definition":"written"}|})
      (keeper_post made {|{"keeper_id":"keeper-1"}|});
    check_reply
      "the same Keeper again"
      (200, {|{"keeper_id":"keeper-1","record":"existing","definition":"existing"}|})
      (keeper_post made {|{"keeper_id":"keeper-1"}|});
    check_reply
      "the same Keeper with a mode it does not have"
      ( 409
      , {|{"error":"You made this Keeper before, and its instructions or its activation mode differ. Nothing was changed. Use another name for a Keeper with these."}|} )
      (keeper_post made {|{"keeper_id":"keeper-1","activation_mode":"autonomous"}|});
    check_reply
      "and with the one it has"
      (200, {|{"keeper_id":"keeper-1","record":"existing","definition":"existing"}|})
      (keeper_post made {|{"activation_mode":"on_demand","keeper_id":"keeper-1"}|});
    (* Python writes Korean text as [\uXXXX], twice its bytes. The length that
       counts is the text's, so the body is read whole and then judged. *)
    check_reply
      "long instructions a client escaped"
      (400, {|{"error":"The instructions are longer than 12288 bytes."}|})
      (keeper_post
         made
         (Printf.sprintf
            {|{"keeper_id":"keeper-long","instructions":"%s"}|}
            (String.concat "" (List.init 12289 (fun _ -> {|\u0061|})))));
    check_reply
      "a Runtime no one made"
      (404, {|{"error":"No Runtime of yours has this id."}|})
      (keeper_post assign {|{"keeper_id":"keeper-1","runtime_id":"account-2.claude-sonnet-5-5"}|});
    check_reply
      "its owner's Runtime"
      ( 200
      , {|{"keeper_id":"keeper-1","runtime_id":"account-1.claude-sonnet-5-5","record":"assigned"}|} )
      (keeper_post assign {|{"keeper_id":"keeper-1","runtime_id":"account-1.claude-sonnet-5-5"}|});
    check_reply
      "the Keeper on its Runtime"
      (200, listed_keepers t user_id [ "keeper-1", Some "account-1.claude-sonnet-5-5" ])
      (keepers ());
    check_owner_bound_read ~router ~browser:admin ~user_id ~path:made ~rows_field:"keepers";
    (* Plan D2-8: a turn is judged as [Manage_own_keeper] with the person's
       namespace. A turn of a Keeper no one made gets past the gate and stops
       at the records, before any client starts. *)
    let turn = Masc.Auth_preview_keeper.turn_path in
    Alcotest.(check int)
      "a turn without the CSRF token stops at the gate"
      403
      (fst (keeper_post ~csrf:None turn {|{"keeper_id":"keeper-1","message":"hello"}|}));
    check_reply
      "a turn of a Keeper no one made"
      (404, {|{"error":"No Keeper of yours has this name.","code":"unknown_keeper"}|})
      (keeper_post turn {|{"keeper_id":"keeper-2","message":"hello"}|});
    Alcotest.(check int)
      "a connect without the CSRF token stops at the gate"
      403
      (send
         admin
         router
         ~meth:"POST"
         ~path:Masc.Auth_preview.connect_path
         ~headers:[ "Origin", same_origin; "Content-Type", "application/json" ]
         ~body:{|{"integration_id":"claude_code"}|})
        .status;
    Alcotest.(check string)
      "a session and a bearer"
      ("401 " ^ Masc.Auth_gate.reason_to_string Masc.Auth_gate.Several_credentials)
      (whoami router admin ~headers:[ "Authorization", "Bearer " ^ String.make 64 'f' ] ());
    (* Plan L2a: the integrations are read with the session. This workspace
       has no runtime.toml, so the server says it cannot read one. *)
    let integrations () =
      let reply = send admin router ~meth:"GET" ~path:Masc.Server_person_integrations.path in
      reply.status, reply.body
    in
    check_reply
      "a person reaches the integrations"
      (503, {|{"error":"The workspace configuration could not be read."}|})
      (integrations ());
    (* Once the workspace declares its providers, the route reads them: the
       Claude Code one, and not the Antigravity one, which the connect route
       refuses a person by the same rule. *)
    declare_providers t;
    check_reply
      "the integrations of the workspace"
      ( 200
      , {|{"integrations":[{"integration_id":"claude_code","display_name":"Claude Code","connect":["login","key"],"models":["claude-sonnet-5"],"withheld":[],"calls":"allowed"}]}|}
      )
      (integrations ());
    let refused sentence = 400, Yojson.Safe.to_string (`Assoc [ "error", `String sentence ]) in
    check_reply
      "a connect of what a person may not connect"
      (refused
         "Antigravity ACP is not connected in multi-account mode: its credentials are stored in the shared \
          host OS keyring/CLI store, which has no per-user isolation.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"agy"}|});
    (* A client the server knows that the workspace does not declare: an
       account of it could not be used, so its login does not start. *)
    check_reply
      "a connect of a client the workspace does not declare"
      (refused
         "In multi-account mode a login is of a provider this workspace declares, and it declares none of \
          this id.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"codex"}|});
    check_reply
      "a connect of a declared server over HTTP"
      (refused "This integration does not use this kind of account.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"local"}|});
    check_reply
      "a connect of a malformed integration id fails before starting login"
      (refused "In multi-account mode a login requires a valid integration id.")
      (keeper_post Masc.Auth_preview.connect_path {|{"integration_id":"Bad/Id"}|});
    (* With the runtime.toml, a Runtime has the model of the binding of its
       own account's provider that makes its id. The workspace does not
       declare Codex. Claude Code has no binding of claude-opus-9, and only
       Antigravity binds agy-only. *)
    check_reply
      "the models of the Runtimes"
      ( 200
      , answer
          ~account_1_model:(unread "runtime_not_bound")
          ~codex_model:(unread "template_not_declared")
          ~spoiled_model:{|"model":"claude-sonnet-5"|}
          [ "agy-only", unread "runtime_not_bound"
          ; "claude-opus-9", unread "runtime_not_bound"
          ; "claude-sonnet-5", {|"model":"claude-sonnet-5"|}
          ] )
      (accounts ());
    let out = send admin router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ()) in
    Alcotest.(check int) ("signed out: " ^ out.body) 204 out.status;
    Alcotest.(check string)
      "nobody again"
      ("401 " ^ Masc.Auth_gate.reason_to_string Masc.Auth_gate.Credential_required)
      (whoami router admin ());
    Alcotest.(check int)
      "and no subscriptions"
      401
      (send admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path).status;
    Alcotest.(check int)
      "and no integrations"
      401
      (send admin router ~meth:"GET" ~path:Masc.Server_person_integrations.path).status)
;;

(* Only a binding table can outlive its model: a step names the model it
   calls. *)
let a_binding_whose_model_was_removed_is_unavailable () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins" 200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let login_id = String.make 64 'e' in
    connect t ~user_id:(user_of t admin) ~login_id ~integration:"claude_code" [ "claude-sonnet-5" ];
    declare_providers t ~toml:{|[runtime]
default = "claude_code.claude-sonnet-5"

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[claude_code."claude-sonnet-5"]
|};
    let reply = send admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path in
    Alcotest.(check int) ("the accounts: " ^ reply.body) 200 reply.status;
    let open Yojson.Safe.Util in
    Alcotest.(check (list (pair string (option string))))
      "the Runtime says why it has no model"
      [ login_id ^ ".claude-sonnet-5", Some "not_materialized" ]
      (Yojson.Safe.from_string reply.body
       |> member "runtimes"
       |> to_list
       |> List.map (fun row ->
         member "runtime_id" row |> to_string, member "unread" row |> to_string_option)))
;;

(* A PAT through the routes a browser calls (plan C4-10): the person issues
   one with their session, it acts as them where a bearer is read, and once
   they revoke it, it does not. A bearer alone does not reach the PAT routes,
   so a PAT issues no other PAT. *)
let a_pat_acts_until_it_is_revoked () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let issue browser headers =
      send
        browser
        router
        ~meth:"POST"
        ~path:"/api/v1/auth/pats"
        ~headers:(("Content-Type", "application/json") :: headers)
        ~body:
          {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
    in
    let issued = issue admin (changing ~csrf ()) in
    Alcotest.(check int) ("issued: " ^ issued.body) 200 issued.status;
    let pat_id, token =
      match member "pat_id" issued, member "token" issued with
      | Some (`String pat_id), Some (`String token) -> pat_id, token
      | _ -> Alcotest.failf "no PAT in %S" issued.body
    in
    let listed = send admin router ~meth:"GET" ~path:"/api/v1/auth/pats" in
    Alcotest.(check int) ("listed: " ^ listed.body) 200 listed.status;
    Alcotest.(check (pair bool bool))
      "the list holds the PAT and not its token"
      (true, false)
      (contains ~sub:pat_id listed.body, contains ~sub:token listed.body);
    check_owner_bound_read ~router ~browser:admin ~user_id:(user_of t admin)
      ~path:"/api/v1/auth/pats" ~rows_field:"pats";
    let bearer = [ "Authorization", "Bearer " ^ token ] in
    Alcotest.(check string)
      "the PAT acts as the Admin"
      "200 admin human by pat"
      (whoami router (fresh_browser ()) ~headers:bearer ());
    Alcotest.(check int)
      "a bearer alone issues no PAT"
      401
      (issue (fresh_browser ()) (bearer @ changing ())).status;
    let revoked =
      send admin router ~meth:"DELETE" ~path:("/api/v1/auth/pats/" ^ pat_id) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("revoked: " ^ revoked.body) 204 revoked.status;
    Alcotest.(check string)
      "the revoked PAT does not act"
      ("401 " ^ Masc.Auth_gate.reason_to_string (Masc.Auth_gate.Pat_refused Authz_pat.Ended))
      (whoami router (fresh_browser ()) ~headers:bearer ()))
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
          {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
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
    (* The tools. *)
    let listed = as_pat (rpc ~id:2 "tools/list") in
    Alcotest.(check int) ("tools/list: " ^ listed.body) 200 listed.status;
    Alcotest.(check (list string))
      "the tools"
      [ "masc_whoami"
      ; "masc_my_runtimes"
      ; "masc_my_keepers"
      ; "masc_my_keeper_create"
      ; "masc_my_keeper_assign"
      ; "masc_my_keeper_readers"
      ; "masc_my_keeper_turn"
      ; "masc_my_keeper_conversation_new"
      ; "masc_my_keeper_conversation"
      ; "masc_my_keeper_conversation_delete"
      ; "masc_my_patches"
      ; "masc_my_patch_jacks"
      ; "masc_my_patch_save"
      ; "masc_my_patch_delete"
      ]
      (match at [ "result"; "tools" ] listed with
       | `List tools ->
         List.map
           (function
             | `Assoc fields ->
               (match List.assoc_opt "name" fields with
                | Some (`String name) -> name
                | _ -> Alcotest.failf "a tool without a name in %S" listed.body)
             | _ -> Alcotest.failf "a tool that is no object in %S" listed.body)
           tools
       | _ -> Alcotest.failf "no tools in %S" listed.body);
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
    Alcotest.(check string)
      "the revoked PAT sends no message"
      ("401 " ^ Masc.Auth_gate.reason_to_string (Masc.Auth_gate.Pat_refused Authz_pat.Ended))
      (whoami_line (as_pat (rpc ~id:13 "tools/list"))))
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
           {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":%s},"expires_at_ms":null}|}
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
         ~self_effects:Effect.(Set.of_list [ Invoke_model; Use_tool ])
         ~draw:(fun () -> "grant-1")
     with
     | Ok (_ : Grant_id.t) -> ()
     | Error error -> Alcotest.fail (Authz_runtime.error_detail error));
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
          {|{"provider_accounts":[{"provider_account_id":"account-1","kind":"login","integration_id":"claude_code"},{"provider_account_id":"%s","kind":"login","integration_id":"claude_code"}],"runtimes":[{"runtime_id":"account-1.claude-sonnet-5-5","provider_account_id":"account-1","model":null,"unread":"runtime_not_bound"},{"runtime_id":"%s.claude-sonnet-5","provider_account_id":"%s","model":"claude-sonnet-5"}]}|}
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
    let definition_path name =
      let keeper_id = get_ok (Keeper_id.of_string name) in
      let keepers =
        match Authz_zone.read t.routes.R.zone with
        | Error uncertain -> Alcotest.fail (Authz_zone.uncertain_to_string uncertain)
        | Ok trusted ->
          Authz_keeper.owned (trusted :> Authz_zone.snapshot).Authz_zone.state user_id
      in
      let engine_name =
        match List.assoc_opt keeper_id keepers with
        | Some keeper -> Engine_name.to_string keeper.Authz_keeper_state.engine_name
        | None -> Alcotest.failf "the person owns no Keeper %s" name
      in
      Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:t.base engine_name
    in
    let defined name =
      match Masc.Keeper_types_profile_toml.inspect_keeper_toml (definition_path name) with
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
      ("true", error_json "No Runtime of yours has this id.")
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
    (* A Keeper name is a person's own (issue #51073). *)
    check
      "they make a Keeper of the same name"
      ("false", {|{"keeper_id":"keeper-1","record":"made","definition":"written"}|})
      (result theirs "masc_my_keeper_create" ~arguments:(keeper "keeper-1"));
    check
      "which is theirs, with no Runtime"
      ("false", listed_keepers t (user_of t other) [ "keeper-1", None ])
      (result theirs "masc_my_keepers");
    check
      "a Runtime of the first person is not theirs to give it"
      ("true", error_json "No Runtime of yours has this id.")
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
      , route_error ~code:"keeper_has_no_runtime" "The Keeper has no Runtime. Give it one of yours first."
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
      , route_error ~code:"keeper_has_no_runtime" "The Keeper has no Runtime. Give it one of yours first."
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

(* A PAT of the person of [browser] on every Runtime, with these effects. *)
let pat_with router browser ~csrf effects =
  let issued =
    send
      browser
      router
      ~meth:"POST"
      ~path:"/api/v1/auth/pats"
      ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
      ~body:
        (Printf.sprintf
           {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":%s},"expires_at_ms":null}|}
           effects)
  in
  match member "token" issued with
  | Some (`String token) -> token
  | _ -> Alcotest.failf "no PAT in %S" issued.body
;;

(* #60566: while the engine starts, [POST /mcp] is answered by the person
   endpoint, whose tools are not the engine's. A client that connected then
   keeps a [subscriptions/listen] stream. When the engine is ready
   ([Server_runtime_bootstrap.start_engine] broadcasts) the stream carries
   [notifications/tools/list_changed], and the client lists the tools again
   without reconnecting. A listen request with no [notifications] object is
   answered with the error. *)
let a_listen_opened_while_the_engine_starts_hears_the_tools_change () =
  with_installation (fun t ->
    Fun.protect ~finally:Mcp_subscriptions.reset_for_test (fun () ->
      let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
        ~observer_cursor:no_observer_position t.router in
      let admin = fresh_browser () in
      Alcotest.(check int)
        "the Admin joins"
        200
        (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
      let bearer = [ "Authorization", "Bearer " ^ pat_with router admin ~csrf:(csrf_of t admin) {|["read_state"]|} ] in
      (* subscriptions/listen exists only in 2026-07-28, so the request names
         that revision in its headers and in params._meta. *)
      let revision = Mcp_transport_protocol.protocol_version_2026_07_28 in
      let routing = [ "MCP-Protocol-Version", revision; "Mcp-Method", "subscriptions/listen" ] in
      let listen ~id notifications =
        rpc
          ~id
          "subscriptions/listen"
          ~params:
            (`Assoc
                (notifications
                 @ [ ( "_meta"
                     , `Assoc
                         [ Mcp_transport_protocol.protocol_version_meta_key, `String revision
                         ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc []
                         ] )
                   ]))
      in
      let refused = mcp ~headers:(bearer @ routing) (fresh_browser ()) router (listen ~id:7 []) in
      Alcotest.(check (pair int string))
        ("a listen with no notifications object: " ^ refused.body)
        (wire Masc.Mcp_error_code.Invalid_params, "notifications must be a unique object")
        ( error_code refused
        , match at [ "error"; "message" ] refused with
          | `String message -> message
          | _ -> Alcotest.failf "no error message in %S" refused.body );
      let before = Mcp_subscriptions.count () in
      let output, drain =
        open_exchange
          ~authority
          router
          ~meth:"POST"
          ~path:Server_person_mcp.path
          ~headers:(mcp_headers @ bearer @ routing)
          ~body:(listen ~id:8 [ "notifications", `Assoc [ "toolsListChanged", `Bool true ] ])
      in
      let until sub =
        match
          Eio.Time.with_timeout (Eio.Stdenv.clock t.env) 5.0 (fun () ->
            let rec loop () =
              ignore (drain () : bool);
              if contains ~sub (Buffer.contents output)
              then Ok ()
              else (
                Eio.Fiber.yield ();
                loop ())
            in
            loop ())
        with
        | Ok () -> ()
        | Error `Timeout -> Alcotest.failf "no %s within 5s; the stream wrote %S" sub (Buffer.contents output)
      in
      until "notifications/subscriptions/acknowledged";
      Alcotest.(check int) "the stream is subscribed" (before + 1) (Mcp_subscriptions.count ());
      Masc.Mcp_server_eio_protocol.broadcast_tools_list_changed ();
      until "notifications/tools/list_changed";
      let ended = Mcp_subscriptions.shut_down ~reason:"test end" in
      Alcotest.(check int) "the stream took its closing messages" 1 ended.Mcp_subscriptions.closed;
      until {|"resultType":"complete"|}))
;;

(* The folder of the Keeper definitions, which a server makes when it starts.
   Without it no Keeper is known to be missing. *)
let make_keepers_folder t = Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path:t.base)

(* The patch that a save answers with. *)
let saved_patch (flag, text) =
  Alcotest.(check string) ("a save: " ^ text) "false" flag;
  Yojson.Safe.Util.member "patch" (Yojson.Safe.from_string text)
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
      "read without use_tool, it is neither mine nor editable, as GraphQL answers"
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
      (result writer "masc_my_patch_delete" ~arguments:mine))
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
      ; {|{"jack":"keeper:alpha.out.connector_answer","produced":true,"operator_only":false,"own_keeper_only":true}|}
      ; {|{"jack":"keeper:alpha.in.inbox","operator_only":false,"own_keeper_only":false}|}
      ; {|{"jack":"keeper:alpha.in.connector_turn","operator_only":false,"own_keeper_only":true}|}
      ; {|{"jack":"keeper:alpha.in.connector_reply","operator_only":false,"own_keeper_only":true}|}
      ]
      (let alpha = jacks ~module_:"keeper:alpha" () in
       [ row "out_jacks" "keeper:alpha.out.turn_closed" alpha
       ; row "out_jacks" "keeper:alpha.out.connector_message" alpha
       ; row "out_jacks" "keeper:alpha.out.connector_answer" alpha
       ; row "in_jacks" "keeper:alpha.in.inbox" alpha
       ; row "in_jacks" "keeper:alpha.in.connector_turn" alpha
       ; row "in_jacks" "keeper:alpha.in.connector_reply" alpha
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

(* The status of the answer, and its code when it has one. *)
let told (reply : reply) =
  ( reply.status
  , match member "code" reply with
    | Some (`String code) -> code
    | Some _ | None -> "" )
;;

(* The removal of a key account over the route (RFC
   a-persons-api-key-is-their-own-provider-account 3.6): what a request needs
   to reach it, and what it is told. What a removal does to the files and the
   log is tested in test_server_key_account_purge. *)
let a_person_removes_a_key_account () =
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
    let linked = function
      | Ok () -> ()
      | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error)
    in
    (* The record of a key account comes before its files, and an account
       whose files were never made is removed too. *)
    let on_key = "account-on-a-key" in
    linked
      (Authz_provider_account.link_key
         t.routes.R.zone
         ~user_id
         ~provider_account_id:(get_ok (Provider_account_id.of_string on_key))
         ~integration_id:(get_ok (Integration_id.of_string "claude_code")));
    let on_login = "account-on-a-login" in
    linked
      (Authz_provider_account.link
         t.routes.R.zone
         ~user_id
         ~provider_account_id:(get_ok (Provider_account_id.of_string on_login))
         ~integration_id:(get_ok (Integration_id.of_string "claude_code")));
    let pat = pat_with router admin ~csrf in
    let remove ?(browser = fresh_browser ()) headers id =
      send browser router ~meth:"DELETE" ~path:(Server_key_account.entry_prefix ^ id) ~headers
    in
    let by_token token id = told (remove [ "Authorization", "Bearer " ^ token ] id) in
    Alcotest.(check int) "a request with no credential" 401 (remove [] on_key).status;
    Alcotest.(check int)
      "the session without its token"
      403
      (remove ~browser:admin (changing ()) on_key).status;
    Alcotest.(check int)
      "a PAT that manages Keepers and no provider account"
      403
      (remove [ "Authorization", "Bearer " ^ pat {|["manage_own_keeper","read_state"]|} ] on_key).status;
    let owner = pat {|["manage_own_provider"]|} in
    Alcotest.(check (pair int string))
      "an account no record links"
      (404, "unknown_account")
      (by_token owner "account-of-nobody");
    Alcotest.(check (pair int string))
      "an account that holds a login"
      (400, "not_a_key_account")
      (by_token owner on_login);
    let removed = remove ~browser:admin (changing ~csrf ()) on_key in
    Alcotest.(check int) ("the session with its token: " ^ removed.body) 200 removed.status;
    Alcotest.(check (option string))
      "the answer names the account"
      (Some on_key)
      (match member "provider_account_id" removed with
       | Some (`String id) -> Some id
       | Some _ | None -> None);
    Alcotest.(check (pair int string))
      "the removed account, again"
      (404, "unknown_account")
      (by_token owner on_key))
;;

(* The registration of a key over the route (RFC
   a-persons-api-key-is-their-own-provider-account 3.3): what a request needs
   to reach it, what it is told, and that the removal route takes the account
   it made. What a registration leaves on the server is tested in
   test_server_key_account_registration. The key is made up. *)
let a_person_registers_a_key () =
  with_installation (fun t ->
    declare_providers t;
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let user_id = user_of t admin in
    let pat = pat_with router admin ~csrf in
    let key = "sk-test-a-key-over-the-route" in
    let register ?(browser = fresh_browser ()) ?(integration = "claude_code") headers =
      send
        browser
        router
        ~meth:"POST"
        ~path:Server_key_account.path
        ~headers:(("Content-Type", "application/json") :: headers)
        ~body:(Yojson.Safe.to_string (`Assoc [ "integration_id", `String integration; "key", `String key ]))
    in
    let accounts () =
      List.length (Authz_provider_account.owned (Authz_zone.snapshot t.routes.R.zone).Authz_zone.state user_id)
    in
    Alcotest.(check int) "a request with no credential" 401 (register []).status;
    Alcotest.(check int) "the session without its token" 403 (register ~browser:admin (changing ())).status;
    Alcotest.(check int)
      "a PAT that manages Keepers and no provider account"
      403
      (register [ "Authorization", "Bearer " ^ pat {|["manage_own_keeper","read_state"]|} ]).status;
    Alcotest.(check int) "the requests that were turned away recorded no account" 0 (accounts ());
    let refused = register ~browser:admin ~integration:"agy" (changing ~csrf ()) in
    Alcotest.(check (pair int string))
      "a provider whose key is not taken"
      (400, "integration_takes_no_key")
      (told refused);
    Alcotest.(check bool) "that answer holds nothing of the key" false (contains ~sub:key refused.body);
    let registered = register ~browser:admin (changing ~csrf ()) in
    Alcotest.(check int) ("the session with its token: " ^ registered.body) 200 registered.status;
    Alcotest.(check bool) "the answer holds nothing of the key" false (contains ~sub:key registered.body);
    let account =
      match member "provider_account_id" registered, member "kind" registered with
      | Some (`String id), Some (`String "key") -> id
      | (Some _ | None), (Some _ | None) -> Alcotest.failf "no key account in %S" registered.body
    in
    Alcotest.(check int) "the log holds the account" 1 (accounts ());
    (* The list of the accounts of the person (RFC 3.8): the kind, the
       integration the record names, and whether the key file gives a key. *)
    let listed () =
      let reply = send admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path in
      reply.status, reply.body
    in
    Alcotest.(check (pair int string))
      "the list of the accounts, after the registration"
      ( 200
      , Printf.sprintf
          {|{"provider_accounts":[{"provider_account_id":"%s","kind":"key","key":"readable","integration_id":"claude_code"}],"runtimes":[]}|}
          account )
      (listed ());
    let by_token = register [ "Authorization", "Bearer " ^ pat {|["manage_own_provider"]|} ] in
    Alcotest.(check int) ("a PAT that manages provider accounts: " ^ by_token.body) 200 by_token.status;
    Alcotest.(check int) "the same key again is a second account" 2 (accounts ());
    (* The replacement of the key of the account goes through the same
       gate (the same RFC, 3.7). *)
    let replace ?(browser = fresh_browser ()) headers =
      send
        browser
        router
        ~meth:"PUT"
        ~path:(Server_key_account.entry_prefix ^ account)
        ~headers:(("Content-Type", "application/json") :: headers)
        ~body:(Yojson.Safe.to_string (`Assoc [ "key", `String "sk-test-another-key-over-the-route" ]))
    in
    Alcotest.(check int) "a replacement with no credential" 401 (replace []).status;
    Alcotest.(check int) "a replacement by the session without its token" 403 (replace ~browser:admin (changing ())).status;
    Alcotest.(check int)
      "a replacement by a PAT that manages Keepers and no provider account"
      403
      (replace [ "Authorization", "Bearer " ^ pat {|["manage_own_keeper","read_state"]|} ]).status;
    let replaced = replace ~browser:admin (changing ~csrf ()) in
    Alcotest.(check (pair int string))
      "the replacement of its key, by the session with its token"
      (200, Printf.sprintf {|{"provider_account_id":"%s","old_keys_removed":true}|} account)
      (replaced.status, replaced.body);
    Alcotest.(check int) "a replacement makes no account" 2 (accounts ());
    let removed =
      send admin router ~meth:"DELETE" ~path:(Server_key_account.entry_prefix ^ account) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("the removal of the account it made: " ^ removed.body) 200 removed.status;
    let status, after = listed () in
    Alcotest.(check int) "the list of the accounts, after the removal" 200 status;
    Alcotest.(check bool) "the removed account is not in it" false (contains ~sub:account after);
    Alcotest.(check bool) "and nothing of the key is" false (contains ~sub:key after))
;;

(* HTTP API-key providers (RFC 3.9): listed with connect=["key"] (no login),
   eligible HTTP keys register/list/rotate/remove cleanly without creating any
   CLI account home, while vertex-gemini and uncredentialed local HTTP servers
   stay excluded, and POST /auth/connect refuses HTTP providers. *)
let an_http_provider_key_over_the_routes () =
  with_installation (fun t ->
    let config_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path:t.base) "config" in
    Fs_compat.mkdir_p config_dir;
    Out_channel.with_open_bin
      (Filename.concat config_dir Config_dir_resolver.runtime_toml_filename)
      (fun out ->
        output_string
          out
          {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[runtime.orders.http]
steps = [
  { service = "openrouter", model = "anthropic/claude-sonnet-5" },
  { service = "custom_http", model = "custom-tool-model" },
  { service = "custom_http", model = "custom-notools" },
]

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[providers.openrouter]
display-name = "OpenRouter"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[providers.openrouter.credentials]
type = "inline"
value = "sk-operator-http-secret-must-not-leak"

[providers.openrouter.headers]
x-operator-secret = "op-http-header-must-not-leak"

[providers.custom_http]
display-name = "Custom HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[providers.custom_http.credentials]
type = "env"
key = "MASC_TEST_UNUSED_HTTP_ENV_KEY"

[providers.local]
display-name = "Local server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.vertex]
display-name = "Vertex Gemini"
protocol = "vertex-gemini"
endpoint = "https://us-central1-aiplatform.googleapis.com/v1"

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000

[runtime.services.openrouter.models."anthropic/claude-sonnet-5"]
max-context = 200000
tools-support = false

[runtime.services.custom_http.models.custom-tool-model]
max-context = 128000
tools-support = true

[runtime.services.custom_http.models.custom-tool-model.capabilities]
supports-tool-choice = true

[runtime.services.custom_http.models.custom-notools]
max-context = 128000
tools-support = false
|});
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let integrations = send admin router ~meth:"GET" ~path:Masc.Server_person_integrations.path in
    Alcotest.(check int) ("integrations 200: " ^ integrations.body) 200 integrations.status;
    let offered =
      match Yojson.Safe.from_string integrations.body with
      | `Assoc fields ->
        (match List.assoc_opt "integrations" fields with
         | Some (`List rows) -> rows
         | _ -> Alcotest.failf "expected integrations list in %S" integrations.body)
      | _ -> Alcotest.failf "expected JSON object in %S" integrations.body
    in
    let find_integration id =
      List.find_opt
        (function
          | `Assoc fields -> List.assoc_opt "integration_id" fields = Some (`String id)
          | _ -> false)
        offered
    in
    Alcotest.(check bool) "local stays excluded from integrations" false (Option.is_some (find_integration "local"));
    Alcotest.(check bool) "vertex stays excluded from integrations" false (Option.is_some (find_integration "vertex"));
    (match find_integration "openrouter" with
     | Some (`Assoc fields) ->
       Alcotest.(check bool)
         "openrouter offers connect=[\"key\"]"
         true
         (List.assoc_opt "connect" fields = Some (`List [ `String "key" ]));
       Alcotest.(check bool)
         "openrouter resolves catalog model tools-support=true despite TOML false"
         true
         (List.assoc_opt "models" fields = Some (`List [ `String "anthropic-claude-sonnet-5" ]));
       Alcotest.(check bool)
         "openrouter calls allowed"
         true
         (List.assoc_opt "calls" fields = Some (`String "allowed"))
     | _ -> Alcotest.failf "missing openrouter in %S" integrations.body);
    (match find_integration "custom_http" with
     | Some (`Assoc fields) ->
       Alcotest.(check bool)
         "custom_http offers connect=[\"key\"]"
         true
         (List.assoc_opt "connect" fields = Some (`List [ `String "key" ]));
       Alcotest.(check bool)
         "custom_http offers tool-capable model"
         true
         (List.assoc_opt "models" fields = Some (`List [ `String "custom-tool-model" ]));
       Alcotest.(check bool)
         "custom_http withholds toolless model"
         true
         (List.assoc_opt "withheld" fields
          = Some (`List [ `Assoc [ "model", `String "custom-notools"; "reason", `String "tools_not_declared" ] ]))
     | _ -> Alcotest.failf "missing custom_http in %S" integrations.body);
    let connect_http =
      send
        admin
        router
        ~meth:"POST"
        ~path:Masc.Auth_preview.connect_path
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:{|{"integration_id":"openrouter"}|}
    in
    Alcotest.(check int) "POST /auth/connect rejects HTTP provider" 400 connect_http.status;
    let vertex_refused =
      send
        admin
        router
        ~meth:"POST"
        ~path:Server_key_account.path
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:{|{"integration_id":"vertex","key":"sk-person-vertex-denied"}|}
    in
    Alcotest.(check (pair int string))
      "POST /setup/accounts/key rejects vertex-gemini"
      (400, "integration_takes_no_key")
      (told vertex_refused);
    let key = "sk-person-http-key-first" in
    let registered =
      send
        admin
        router
        ~meth:"POST"
        ~path:Server_key_account.path
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:(Yojson.Safe.to_string (`Assoc [ "integration_id", `String "openrouter"; "key", `String key ]))
    in
    Alcotest.(check int) ("openrouter key registered: " ^ registered.body) 200 registered.status;
    Alcotest.(check bool) "registration body leaks no person key" false (contains ~sub:key registered.body);
    Alcotest.(check bool)
      "registration body leaks no operator key"
      false
      (contains ~sub:"sk-operator-http-secret-must-not-leak" registered.body);
    let account =
      match member "provider_account_id" registered, member "kind" registered with
      | Some (`String id), Some (`String "key") -> id
      | _ -> Alcotest.failf "missing HTTP key account id in %S" registered.body
    in
    let user_id = user_of t admin in
    let namespace =
      match Authz_principal_state.find_membership (Authz_zone.snapshot t.routes.R.zone).Authz_zone.state.Authz_state.principals user_id with
      | Some m -> m.Authz_principal_state.account_home_namespace
      | None -> Alcotest.fail "missing membership for admin"
    in
    let runtime_root = Runtime_account_home_layout.person_runtime_root ~base_path:t.base ~namespace in
    Alcotest.(check bool) "no CLI clients folder created for HTTP key" false (Sys.file_exists (Filename.concat runtime_root "clients"));
    let listed = send admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path in
    Alcotest.(check (pair int string))
      "provider-accounts lists HTTP key account as readable"
      ( 200
      , Printf.sprintf
          {|{"provider_accounts":[{"provider_account_id":"%s","kind":"key","key":"readable","integration_id":"openrouter"}],"runtimes":[]}|}
          account )
      (listed.status, listed.body);
    let rotated = "sk-person-http-key-rotated" in
    let replaced =
      send
        admin
        router
        ~meth:"PUT"
        ~path:(Server_key_account.entry_prefix ^ account)
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:(Yojson.Safe.to_string (`Assoc [ "key", `String rotated ]))
    in
    Alcotest.(check (pair int string))
      "openrouter key rotation succeeds"
      (200, Printf.sprintf {|{"provider_account_id":"%s","old_keys_removed":true}|} account)
      (replaced.status, replaced.body);
    Alcotest.(check bool) "rotation still creates no CLI clients folder" false (Sys.file_exists (Filename.concat runtime_root "clients"));
    let removed =
      send
        admin
        router
        ~meth:"DELETE"
        ~path:(Server_key_account.entry_prefix ^ account)
        ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("openrouter key removed: " ^ removed.body) 200 removed.status;
    let after = send admin router ~meth:"GET" ~path:Masc.Auth_preview.provider_accounts_path in
    Alcotest.(check bool) "removed HTTP account gone from listing" false (contains ~sub:account after.body);
    Alcotest.(check bool) "removed HTTP account leaks no key" false (contains ~sub:rotated after.body))
;;

(* Bytes another writer added to the log: the next commit finds the end moved
   and stops the log. From then on no route decides on the state the zone
   holds. A person who signed in before gets a 503 where they read or change
   anything of theirs, the answer names no path of the server, and the browser
   keeps its cookie for when the files are read again. *)
let a_stopped_zone_answers_no_person () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    let back = sign_in t admin ~user_id:583231 ~fields:[ "invite", admin_token; "return_to", "/" ] in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    Alcotest.(check string)
      "the Admin, while the zone can be trusted"
      "200 admin human by session"
      (whoami router admin ());
    let csrf = csrf_of t admin in
    let user_id = user_of t admin in
    Out_channel.with_open_gen
      [ Open_append; Open_binary ]
      0o600
      (Authz_log.path_of_base_path ~base_path:t.base)
      (fun channel -> Out_channel.output_string channel "{}\n");
    (match
       Authz_provider_account.link
         t.routes.R.zone
         ~user_id
         ~provider_account_id:(get_ok (Provider_account_id.of_string "account-1"))
         ~integration_id:(get_ok (Integration_id.of_string "claude_code"))
     with
     | Ok () -> Alcotest.fail "the zone wrote over a log another writer moved"
     | Error error ->
       (* The route of the subscription connection gives this text to the
          person (Server_setup_account_login). *)
       Alcotest.(check bool)
         "the failure of the link names no path of the server"
         false
         (contains ~sub:(Filename.dirname t.base) (Authz_provider_account.error_to_string error)));
    let root = Filename.dirname t.base in
    let unavailable label (reply : reply) =
      Alcotest.(check int) (label ^ ": " ^ reply.body) 503 reply.status;
      Alcotest.(check bool) (label ^ " names no path of the server") false (contains ~sub:root reply.body)
    in
    List.iter
      (fun path -> unavailable path (send admin router ~meth:"GET" ~path))
      [ "/api/v1/auth/whoami"
      ; "/auth/session"
      ; Masc.Auth_preview.provider_accounts_path
      ; Masc.Auth_preview_keeper.keepers_path
      ];
    unavailable
      "who-am-I with no credential"
      (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/auth/whoami");
    unavailable
      "a Keeper"
      (send
         admin
         router
         ~meth:"POST"
         ~path:Masc.Auth_preview_keeper.keepers_path
         ~headers:(changing ~csrf () @ [ "Content-Type", "application/json" ])
         ~body:{|{"keeper_id":"keeper-1"}|});
    unavailable
      "the sign-out"
      (send admin router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ()));
    Alcotest.(check (list string))
      "the browser keeps the session"
      [ Q.session_cookie ]
      (List.map fst admin.cookies);
    unavailable "a new sign-in" (sign_in t (fresh_browser ()) ~user_id:583231))
;;

(* The request whose commit finds the end of the log moved is the one that
   stops the log. Its answer is one fixed sentence too, and names no path of
   the server: the reason is in the log of the server. *)
let the_request_that_meets_a_moved_log_names_no_path () =
  let signed_in_admin t =
    let admin = fresh_browser () in
    let back = sign_in t admin ~user_id:583231 ~fields:[ "invite", admin_token; "return_to", "/" ] in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    let csrf = csrf_of t admin in
    Out_channel.with_open_gen
      [ Open_append; Open_binary ]
      0o600
      (Authz_log.path_of_base_path ~base_path:t.base)
      (fun channel -> Out_channel.output_string channel "{}\n");
    admin, csrf
  in
  let not_recorded label t (reply : reply) =
    Alcotest.(check int) (label ^ ": " ^ reply.body) 503 reply.status;
    Alcotest.(check (option string))
      (label ^ ": what the person is told")
      (Some "The server could not finish recording this. Try again later.")
      (match member "error" reply with
       | Some (`String text) -> Some text
       | Some _ | None -> None);
    Alcotest.(check bool)
      (label ^ " names no path of the server")
      false
      (contains ~sub:(Filename.dirname t.base) reply.body)
  in
  with_installation (fun t ->
    let admin, csrf = signed_in_admin t in
    not_recorded
      "the sign-out"
      t
      (send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ())));
  with_installation (fun t ->
    let admin, csrf = signed_in_admin t in
    not_recorded
      "an allowlist registration"
      t
      (register t admin ~csrf {|{"provider":"github","user_id":7}|}))
;;

let what_the_server_reads () =
  with_installation (fun t ->
    let check label expected (reply : reply) = Alcotest.(check int) (label ^ ": " ^ reply.body) expected reply.status in
    let b = fresh_browser () in
    check "a start from another origin" 403 (start t ~headers:[ "Origin", "https://evil.example" ] b []);
    check "a start with no origin" 403 (start t ~headers:[] b []);
    check "a start with two origins" 403 (start t ~headers:[ "Origin", same_origin; "Origin", same_origin ] b []);
    check "a field twice" 400 (start t b [ "return_to", "/"; "return_to", "/a" ]);
    check
      "a value with a bare comma"
      400
      (send b t.router ~meth:"POST" ~path:"/auth/github/start" ~headers:[ "Origin", same_origin ] ~body:"return_to=/a,b");
    check
      "empty sequences"
      303
      (send b t.router ~meth:"POST" ~path:"/auth/github/start" ~headers:[ "Origin", same_origin ] ~body:"&return_to=/&&");
    check
      "a field with no name"
      400
      (send b t.router ~meth:"POST" ~path:"/auth/github/start" ~headers:[ "Origin", same_origin ] ~body:"=");
    check
      "a body over the bound"
      413
      (send
         b
         t.router
         ~meth:"POST"
         ~path:"/auth/github/start"
         ~headers:[ "Origin", same_origin ]
         ~body:(String.make (Server_login_http.max_request_bytes + 1) 'a'));
    let back = send b t.router ~meth:"GET" ~path:"/auth/github/callback?state=s&code=c" in
    check "a callback with no transaction" 401 back;
    Alcotest.(check (list string)) "it clears the transaction cookie" [ Q.transaction_cookie ] (written_cookies back);
    let admin = fresh_browser () in
    check "the Admin joins" 200 (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231);
    let csrf = csrf_of t admin in
    check
      "a session read with a bearer"
      401
      (send admin t.router ~meth:"GET" ~path:"/auth/session" ~headers:[ "Authorization", "Bearer x" ]);
    (* A browser sends one session cookie, so these are written by hand. *)
    let one = Q.session_cookie ^ "=" ^ List.assoc Q.session_cookie admin.cookies in
    let in_one_field = [ "Cookie", one ^ "; " ^ one ] in
    let by_hand ~meth ~path headers = send (fresh_browser ()) t.router ~meth ~path ~headers in
    check "a session read with the cookie twice" 401 (by_hand ~meth:"GET" ~path:"/auth/session" in_one_field);
    check
      "a session read with the cookie in two fields"
      401
      (by_hand ~meth:"GET" ~path:"/auth/session" [ "Cookie", one; "Cookie", one ]);
    check
      "a sign-out with the cookie twice"
      401
      (by_hand ~meth:"POST" ~path:"/auth/logout" (in_one_field @ changing ~csrf ()));
    check
      "a start with the cookie twice"
      401
      (by_hand ~meth:"POST" ~path:"/auth/github/start" (in_one_field @ [ "Origin", same_origin ]));
    check "the session of the Admin still reads" 200 (send admin t.router ~meth:"GET" ~path:"/auth/session");
    check "a sign-out with no token" 403 (send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ()));
    check
      "a sign-out with no origin"
      403
      (send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~origin:None ~csrf ()));
    Alcotest.(check (list string)) "the refusals keep the cookie" [ Q.session_cookie ] (List.map fst admin.cookies);
    check "an identity that is not JSON" 400 (register t admin ~csrf "provider=github&user_id=9");
    check
      "a removal at the collection"
      405
      (send admin t.router ~meth:"DELETE" ~path:"/api/v1/auth/allowlist" ~headers:(changing ~csrf ()));
    check
      "a removal of an id the allowlist never had"
      404
      (send admin t.router ~meth:"DELETE" ~path:"/api/v1/auth/allowlist/registration-9" ~headers:(changing ~csrf ())))
;;

let the_route_table () =
  with_installation (fun t ->
    let routes = Http.Router.routes t.router in
    Alcotest.(check (list string))
      "the paths"
      [ "/api/v1/auth/allowlist"
      ; "/api/v1/auth/allowlist"
      ; "/api/v1/auth/allowlist/"
      ; "/api/v1/auth/changes"
      ; "/api/v1/auth/invites"
      ; "/api/v1/auth/invites"
      ; "/api/v1/auth/invites/"
      ; "/api/v1/auth/members"
      ; "/api/v1/auth/members/"
      ; "/api/v1/auth/members/"
      ; "/api/v1/auth/members/"
      ; "/api/v1/auth/pats"
      ; "/api/v1/auth/pats"
      ; "/api/v1/auth/pats/"
      ; "/api/v1/auth/permission-sets"
      ; "/api/v1/auth/permission-sets"
      ; "/api/v1/auth/permission-sets/"
      ; "/api/v1/auth/permission-sets/"
      ; "/api/v1/auth/runtimes/"
      ; "/api/v1/auth/runtimes/"
      ; "/api/v1/auth/runtimes/"
      ; "/auth/github/callback"
      ; "/auth/github/start"
      ; "/auth/logout"
      ; "/auth/oidc/callback"
      ; "/auth/oidc/start"
      ; "/auth/session"
      ]
      (List.sort String.compare (List.map (fun route -> route.Http.Router.path) routes));
    List.iter
      (fun route ->
        Alcotest.(check bool)
          (route.Http.Router.path ^ " authenticates through the browser session")
          true
          (route.Http.Router.access = Masc.Route_access.Self_authenticated Masc.Route_access.Browser_session))
      routes)
;;

let the_query_credential () =
  List.iter
    (fun (meth, target, expected) ->
      Alcotest.(check bool)
        target
        expected
        (Server_auth.request_carries_query_credential (Httpun.Request.create meth target)))
    [ `GET, "/events/presence?token=x", true
    ; `GET, "/events/presence?token=", true
    ; `GET, "/mcp?sse_kind=observer&token=x", true
    ; `GET, "/mcp?token=x", false
    ; `GET, "/api/v1/ide/lsp?token=x", true
    ; `POST, "/api/v1/ide/lsp?token=x", false
    ; `GET, "/auth/session?token=x", false
    ; `GET, "/events/presence", false
    ]
;;

let member_lifecycle_over_http () =
  with_installation (fun t ->
    let admin = fresh_browser () in
    Alcotest.(check int)
      "first Admin signs in"
      200
      (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:101).status;
    let admin_csrf = csrf_of t admin in
    let admin_id = User_id.to_string (user_of t admin) in
    let (_ : string) =
      registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":202}|})
    in
    let a_member = fresh_browser () in
    Alcotest.(check int) "Member joins" 200 (sign_in t a_member ~user_id:202).status;
    let member_csrf = csrf_of t a_member in
    let member_id = User_id.to_string (user_of t a_member) in
    let invite_reply =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:"/api/v1/auth/invites"
        ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
        ~body:{|{"role":"admin"}|}
    in
    Alcotest.(check int) ("issue second Admin invite: " ^ invite_reply.body) 200 invite_reply.status;
    let second_invite_token =
      match member "link" invite_reply with
      | Some (`String link) ->
        (match String.split_on_char '#' link with
         | [ _; token ] -> token
         | _ -> Alcotest.failf "unexpected invite link %S" link)
      | _ -> Alcotest.failf "no link in %S" invite_reply.body
    in
    let second_admin = fresh_browser () in
    Alcotest.(check int)
      "second Admin joins"
      200
      (sign_in ~fields:[ "invite", second_invite_token ] t second_admin ~user_id:303).status;
    let second_admin_id = User_id.to_string (user_of t second_admin) in
    (* Disable: non-admin 403, missing CSRF 403, valid 200, unknown action 404 *)
    Alcotest.(check int)
      "Member cannot disable via HTTP"
      403
      (send
         a_member
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/disable")
         ~headers:(changing ~csrf:member_csrf ()))
        .status;
    Alcotest.(check int)
      "Admin without CSRF cannot disable"
      403
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/disable")
         ~headers:(changing ()))
        .status;
    Alcotest.(check int)
      "unknown member POST action is 404"
      404
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/promote")
         ~headers:(changing ~csrf:admin_csrf ()))
        .status;
    let disabled =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:("/api/v1/auth/members/" ^ member_id ^ "/disable")
        ~headers:(changing ~csrf:admin_csrf ())
    in
    Alcotest.(check int) ("disable via HTTP: " ^ disabled.body) 200 disabled.status;
    (* Enable *)
    let enabled =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:("/api/v1/auth/members/" ^ member_id ^ "/enable")
        ~headers:(changing ~csrf:admin_csrf ())
    in
    Alcotest.(check int) ("enable via HTTP: " ^ enabled.body) 200 enabled.status;
    (* Revoke-admin: invalid cause 400, valid cause 200, last Admin 409 *)
    Alcotest.(check int)
      "invalid revoke-admin cause is 400"
      400
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ second_admin_id ^ "/revoke-admin")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
         ~body:{|{"cause":"invalid"}|})
        .status;
    let revoked =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:("/api/v1/auth/members/" ^ second_admin_id ^ "/revoke-admin")
        ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
        ~body:{|{"cause":"operational"}|}
    in
    Alcotest.(check int) ("revoke-admin via HTTP: " ^ revoked.body) 200 revoked.status;
    Alcotest.(check int)
      "revoking the last Admin is 409"
      409
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ admin_id ^ "/revoke-admin")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
         ~body:{|{"cause":"security_incident"}|})
        .status;
    (* Delete: nested subpath 404, last Admin 409, valid member 204 *)
    Alcotest.(check int)
      "DELETE with nested segment is 404"
      404
      (send
         admin
         t.router
         ~meth:"DELETE"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/extra")
         ~headers:(changing ~csrf:admin_csrf ()))
        .status;
    Alcotest.(check int)
      "DELETE last Admin is 409"
      409
      (send
         admin
         t.router
         ~meth:"DELETE"
         ~path:("/api/v1/auth/members/" ^ admin_id)
         ~headers:(changing ~csrf:admin_csrf ()))
        .status;
    let deleted =
      send
        admin
        t.router
        ~meth:"DELETE"
        ~path:("/api/v1/auth/members/" ^ member_id)
        ~headers:(changing ~csrf:admin_csrf ())
    in
    Alcotest.(check int) ("delete member via HTTP: " ^ deleted.body) 204 deleted.status)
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

let dashboard_bridge_rbac_and_sse_matrix () =
  with_installation (fun t ->
    Eio.Switch.run (fun sw ->
      with_unified_router ~t ~sw (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:401).status;
      let admin_csrf = csrf_of t admin in
      let (_ : string) =
        registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":402}|})
      in
      let a_member = fresh_browser () in
      Alcotest.(check int) "Worker joins" 200 (sign_in t a_member ~user_id:402).status;
      let member_csrf = csrf_of t a_member in
      let pat_reply =
        send
          admin
          router
          ~meth:"POST"
          ~path:"/api/v1/auth/pats"
          ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
          ~body:
            {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
      in
      Alcotest.(check int) ("issue read-only PAT: " ^ pat_reply.body) 200 pat_reply.status;
      let read_pat =
        match member "token" pat_reply with
        | Some (`String tok) -> tok
        | _ -> Alcotest.failf "no PAT token in %S" pat_reply.body
      in
      let pat_headers = [ "Authorization", "Bearer " ^ read_pat ] in
      (* Workspace_read route (/api/v1/dashboard/shell):
         Anonymous -> 401; Worker/Admin/Read-PAT -> passes Auth_gate and hits 503 engine_starting. *)
      Alcotest.(check int)
        "anonymous GET /api/v1/dashboard/shell is 401"
        401
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/dashboard/shell").status;
      let booting = send a_member router ~meth:"GET" ~path:"/api/v1/dashboard/shell" in
      Alcotest.(check int)
        "Worker GET /api/v1/dashboard/shell passes auth (503 engine_starting)"
        503
        booting.status;
      Alcotest.(check (option string))
        "the 503 carries the typed server_booting code"
        (Some "server_booting")
        (match member "code" booting with
         | Some (`String code) -> Some code
         | _ -> None);
      Alcotest.(check bool)
        "the 503 names the boot step"
        true
        (match member "step" booting with
         | Some (`String (_ : string)) -> true
         | _ -> false);
      Alcotest.(check int)
        "Admin GET /api/v1/dashboard/shell passes auth (503 engine_starting)"
        503
        (send admin router ~meth:"GET" ~path:"/api/v1/dashboard/shell").status;
      Alcotest.(check int)
        "Read-state PAT GET /api/v1/dashboard/shell passes auth (503 engine_starting)"
        503
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/dashboard/shell" ~headers:pat_headers)
          .status;
      Alcotest.(check int)
        "cross-origin Admin GET /api/v1/dashboard/shell is 403"
        403
        (send
           admin
           router
           ~meth:"GET"
           ~path:"/api/v1/dashboard/shell"
           ~headers:(changing ~origin:(Some "https://evil.example") ()))
          .status;
      (* Admin_only read route (/api/v1/config/schema):
         Anonymous -> 401; Worker -> 403; Admin PAT -> 403; Admin session -> 503 engine_starting. *)
      Alcotest.(check int)
        "anonymous GET /api/v1/config/schema is 401"
        401
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/config/schema").status;
      Alcotest.(check int)
        "Worker GET /api/v1/config/schema is 403"
        403
        (send a_member router ~meth:"GET" ~path:"/api/v1/config/schema").status;
      Alcotest.(check int)
        "Admin PAT GET /api/v1/config/schema is 403 (PATs never get CanAdmin)"
        403
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/config/schema" ~headers:pat_headers)
          .status;
      Alcotest.(check int)
        "Admin session GET /api/v1/config/schema passes RBAC (503 engine_starting)"
        503
        (send admin router ~meth:"GET" ~path:"/api/v1/config/schema").status;
      (* Admin_only mutation route (POST /api/v1/config/patch):
         Worker -> 403; Admin no CSRF -> 403; Admin cross-origin -> 403; Admin + CSRF -> 503. *)
      Alcotest.(check int)
        "Worker POST /api/v1/config/patch is 403"
        403
        (send
           a_member
           router
           ~meth:"POST"
           ~path:"/api/v1/config/patch"
           ~headers:(changing ~csrf:member_csrf ()))
          .status;
      Alcotest.(check int)
        "Admin POST /api/v1/config/patch without CSRF is 403"
        403
        (send admin router ~meth:"POST" ~path:"/api/v1/config/patch" ~headers:(changing ())).status;
      Alcotest.(check int)
        "Admin POST /api/v1/config/patch cross-origin is 403"
        403
        (send
           admin
           router
           ~meth:"POST"
           ~path:"/api/v1/config/patch"
           ~headers:(changing ~origin:(Some "https://evil.example") ~csrf:admin_csrf ()))
          .status;
      Alcotest.(check int)
        "Admin POST /api/v1/config/patch with CSRF passes RBAC (503 engine_starting)"
        503
        (send
           admin
           router
           ~meth:"POST"
           ~path:"/api/v1/config/patch"
           ~headers:(changing ~csrf:admin_csrf ()))
          .status;
      (* Browser_observer_sse (GET /api/v1/auth/events):
         Anonymous -> 401; Query token even with valid cookie -> 401 with Several_credentials
         error (the cookie and the query token are two credentials);
         PAT -> 403; Service credential -> 403; Cross-origin -> 403;
         Malformed Last-Event-ID with valid cookie -> 400 (proves auth passed!). *)
      Alcotest.(check int)
        "anonymous GET /api/v1/auth/events is 401"
        401
        (send (fresh_browser ()) router ~meth:"GET" ~path:Server_account_dashboard_bridge.observer_events_path)
          .status;
      let expected_several_credentials_error =
        Some (`String (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Several_credentials))
      in
      let query_token_reply =
        send
          admin
          router
          ~meth:"GET"
          ~path:(Server_account_dashboard_bridge.observer_events_path ^ "?token=secret-must-reject")
      in
      Alcotest.(check int)
        "query-string ?token= on /api/v1/auth/events is 401 even with valid Admin cookie"
        401
        query_token_reply.status;
      Alcotest.(check bool)
        "query-string ?token= error body names Several_credentials reason"
        true
        (Option.equal
           Yojson.Safe.equal
           expected_several_credentials_error
           (member "error" query_token_reply));
      let query_access_token_reply =
        send
          admin
          router
          ~meth:"GET"
          ~path:(Server_account_dashboard_bridge.observer_events_path ^ "?access_token=secret-must-reject")
      in
      Alcotest.(check int)
        "query-string ?access_token= on /api/v1/auth/events is 401 even with valid Admin cookie"
        401
        query_access_token_reply.status;
      Alcotest.(check bool)
        "query-string ?access_token= error body names Several_credentials reason"
        true
        (Option.equal
           Yojson.Safe.equal
           expected_several_credentials_error
           (member "error" query_access_token_reply));
      Alcotest.(check int)
        "PAT bearer on /api/v1/auth/events is 403 (browser session cookie required)"
        403
        (send
           (fresh_browser ())
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:pat_headers)
          .status;
      let svc_token =
        match
          Authz_service_credential.issue
            t.routes.R.zone
            ~service_id:(get_ok (Service_id.of_string "svc-dashboard-reader"))
            ~draw:(fun () -> "cred-svc-dashboard-1")
        with
        | Ok tok -> Authz_credential_token.Service_credential.to_string tok
        | Error err -> Alcotest.fail (Authz_service_credential.error_to_string err)
      in
      let svc_headers = [ "Authorization", "Bearer " ^ svc_token ] in
      Alcotest.(check int)
        "service credential on /api/v1/auth/events is 403 (browser session cookie required)"
        403
        (send
           (fresh_browser ())
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:svc_headers)
          .status;
      Alcotest.(check int)
        "service credential on Admin_only /api/v1/config/schema is 403"
        403
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/config/schema" ~headers:svc_headers)
          .status;
      Alcotest.(check int)
        "service credential on Workspace_read /api/v1/dashboard/shell passes auth (503 engine_starting)"
        503
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/dashboard/shell" ~headers:svc_headers)
          .status;
      Alcotest.(check int)
        "cross-origin GET /api/v1/auth/events is 403"
        403
        (send
           admin
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:(changing ~origin:(Some "https://evil.example") ()))
          .status;
      (* A startup refusal carries the boot step before an observer can bind
         to the live engine's instance. *)
      List.iter
        (fun (label, browser) ->
          let reply =
            send
              browser
              router
              ~meth:"GET"
              ~path:Server_account_dashboard_bridge.observer_events_path
          in
          Alcotest.(check int) (label ^ " GET /api/v1/auth/events while engine_state=None is 503") 503 reply.status;
          let string_field name =
            match member name reply with
            | Some (`String value) -> Some value
            | _ -> None
          in
          Alcotest.(check (option string))
            (label ^ " observer startup refusal code")
            (Some "server_booting")
            (string_field "code");
          Alcotest.(check (option string))
            (label ^ " observer startup step")
            (Some (Masc.Startup_progress.step_to_string (Masc.Startup_progress.current_step ())))
            (string_field "step"))
        [ "Worker", a_member; "Admin", admin ];
      (* Admin_only RBAC tightening: logs, operator snapshots/digests, and fleet sandbox inventory
         are strictly Admin_only (Worker, PAT, and service credentials all receive 403). *)
      List.iter
        (fun path ->
          Alcotest.(check int)
            ("Worker GET " ^ path ^ " is 403")
            403
            (send a_member router ~meth:"GET" ~path).status;
          Alcotest.(check int)
            ("PAT GET " ^ path ^ " is 403")
            403
            (send (fresh_browser ()) router ~meth:"GET" ~path ~headers:pat_headers).status;
          Alcotest.(check int)
            ("service credential GET " ^ path ^ " is 403")
            403
            (send (fresh_browser ()) router ~meth:"GET" ~path ~headers:svc_headers).status;
          Alcotest.(check int)
            ("Admin GET " ^ path ^ " passes RBAC (503 engine_starting)")
            503
            (send admin router ~meth:"GET" ~path).status)
        [ "/api/v1/dashboard/logs"
        ; "/api/v1/operator"
        ; "/api/v1/operator/digest"
        ; "/api/v1/infra/sandboxes"
        ];
      (* Commit a Keeper owned by a_member to test ownership-scoped memory diff,
         sandbox telemetry, board_reader_of, and SSE event visibility filtering. *)
      let member_uid = user_of t a_member in
      (match
         Z.commit
           t.routes.R.zone
           { Z.author = Authz_records.Author.Authenticated (Principal.Human member_uid)
           ; kind = Authz_record.Kind.Keeper
           ; body =
               get_ok
                 (Authz_keeper_event.to_body
                    (Authz_keeper_event.Made
                       { keeper_id = get_ok (Keeper_id.of_string "keeper-1")
                       ; user_id = member_uid
                       ; engine_name = get_ok (Engine_name.of_string "member-owned-keeper")
                       ; policy_id = get_ok (Policy_id.of_string "policy-1")
                       ; turn_scope = Authorization_scope.all
                       }))
           }
       with
       | Ok (_ : Z.committed) -> ()
       | Error err -> Alcotest.failf "keeper commit failed: %s" (Z.error_detail err));
      (* Keeper-scoped memory diff is strictly owner-only (even non-owner Admin -> 403),
         and sandbox telemetry admits owner OR Admin (non-owner Worker -> 403).
         Publish a live engine state for these checks so Permission CanReadState
         routes reach their handler's with_keeper_access guard rather than 503 engine_starting. *)
      let previous_fs = Fs_compat.get_fs_opt () in
      let previous_state = Server_auth.For_testing.snapshot_server_state () in
      let previous_startup = Masc.Server_startup_state.snapshot () in
      Fun.protect
        ~finally:(fun () ->
          Server_auth.For_testing.restore_server_state previous_state;
          Masc.Server_startup_state.For_testing.restore previous_startup;
          match previous_fs with
          | Some fs -> Fs_compat.set_fs fs
          | None -> Fs_compat.clear_fs ())
        (fun () ->
          Fs_compat.set_fs (Eio.Stdenv.fs t.env);
          let clock = Eio.Stdenv.clock t.env in
          let mono_clock = Eio.Stdenv.mono_clock t.env in
          let net = Eio.Stdenv.net t.env in
          let proc_mgr = Eio.Stdenv.process_mgr t.env in
          let fs = Eio.Stdenv.fs t.env in
          Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
            let live_state =
              Masc.Mcp_server_eio.create_state_eio
                ~sw ~proc_mgr ~fs ~clock ~mono_clock ~net ~base_path:t.base
            in
            ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config live_state) ~agent_name:None);
            Server_auth.publish_server_state live_state;
            Masc.Server_startup_state.For_testing.restore
              { previous_startup with
                state_ready = true
              ; phase = Masc.Server_startup_state.Ready
              };
            Alcotest.(check int)
              "Worker reading unowned Keeper memory diff is 403"
              403
              (send a_member router ~meth:"GET" ~path:"/api/v1/memory/diff?scope=keeper&keeper=other-keeper&window=24h")
                .status;
            Alcotest.(check int)
              "non-owner Admin reading Worker Keeper memory diff is 403"
              403
              (send admin router ~meth:"GET" ~path:"/api/v1/memory/diff?scope=keeper&keeper=member-owned-keeper&window=24h")
                .status;
            Alcotest.(check bool)
              "owner Worker reading own Keeper memory diff passes ownership check (not 401/403/503)"
              true
              (let status =
                 (send a_member router ~meth:"GET" ~path:"/api/v1/memory/diff?scope=keeper&keeper=member-owned-keeper&window=24h")
                   .status
               in
               status <> 401 && status <> 403 && status <> 503);
            (* Keeper-scoped sandbox telemetry: Worker other -> 403, Worker own / Admin -> admitted *)
            Alcotest.(check int)
              "Worker reading unowned Keeper sandbox is 403"
              403
              (send a_member router ~meth:"GET" ~path:"/api/v1/infra/sandboxes/other-keeper").status;
            Alcotest.(check bool)
              "owner Worker reading own Keeper sandbox passes (not 401/403)"
              true
              (let status =
                 (send a_member router ~meth:"GET" ~path:"/api/v1/infra/sandboxes/member-owned-keeper").status
               in
               status <> 401 && status <> 403);
            Alcotest.(check bool)
              "Admin reading any Keeper sandbox passes (not 401/403)"
              true
              (let status =
                 (send admin router ~meth:"GET" ~path:"/api/v1/infra/sandboxes/member-owned-keeper").status
               in
               status <> 401 && status <> 403);
            (* The Keeper a chat-operations path names is the Keeper judged,
               whatever the shape of the path. A blank or escaped-blank first
               segment once left the judge with no Keeper, so the caller's role
               alone decided and a non-owner Admin read and changed another
               member's queued operations. *)
            let chat_reads =
              [ "/chat/operations"
              ; "/chat/operations/op-1"
              ; "/chat/direct-requests"
              ; "/chat/events"
              ; "/turns/turn-1/events"
              ]
            in
            let chat_mutations =
              List.map
                (fun action -> "/chat/operations/op-1/" ^ action)
                [ "edit"; "move-to-end"; "cancel"; "retry-preparation" ]
            in
            let refused_for_keeper label (reply : reply) =
              Alcotest.(check int) (label ^ " is 403") 403 reply.status;
              Alcotest.(check bool)
                (label ^ " is refused by the Keeper judge")
                true
                (contains ~sub:"caller is not authorized for this Keeper" reply.body)
            in
            List.iter
              (fun (caller, csrf, who, keeper) ->
                 List.iter
                   (fun lead ->
                      let path_of suffix = "/api/v1/keepers/" ^ lead ^ keeper ^ suffix in
                      List.iter
                        (fun suffix ->
                           let path = path_of suffix in
                           refused_for_keeper
                             (who ^ " GET " ^ path)
                             (send caller router ~meth:"GET" ~path))
                        chat_reads;
                      List.iter
                        (fun suffix ->
                           let path = path_of suffix in
                           refused_for_keeper
                             (who ^ " POST " ^ path)
                             (send
                                caller
                                router
                                ~meth:"POST"
                                ~path
                                ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
                                ~body:"{}"))
                        chat_mutations)
                   [ ""; "/"; "%20/"; "%0A/" ])
              [ admin, admin_csrf, "non-owner Admin", "member-owned-keeper"
              ; a_member, member_csrf, "non-owner Worker", "other-keeper"
              ]));
      (* Direct unit checks: authorize, board_reader_of, observer_event_visible_to,
         strip_single_user_auth_headers, and live revocation on principal disable. *)
      let trusted =
        match Z.read t.routes.R.zone with
        | Ok trusted -> trusted
        | Error uncertain -> Alcotest.fail (Z.uncertain_detail uncertain)
      in
      let sse_req_of browser =
        { Masc.Auth_gate.credentials =
            { Authz_credential_presentation.authorization = []
            ; internal_token = []
            ; session_cookies = [ List.assoc Q.session_cookie browser.cookies ]
            ; query_credential = false
            }
        ; method_ = Q.Safe
        ; origin = Q.No_origin
        ; csrf = None
        }
      in
      let admin_auth =
        match
          Server_account_dashboard_bridge.authorize
            trusted
            ~now_ms:start_ms
            Server_account_dashboard_bridge.Browser_observer_sse
            (sse_req_of admin)
        with
        | Error answer -> Alcotest.failf "Admin browser EventSource refused: %s" answer.R.body
        | Ok auth -> auth
      in
      let member_auth =
        match
          Server_account_dashboard_bridge.authorize
            trusted
            ~now_ms:start_ms
            Server_account_dashboard_bridge.Browser_observer_sse
            (sse_req_of a_member)
        with
        | Error answer -> Alcotest.failf "Worker browser EventSource refused: %s" answer.R.body
        | Ok auth -> auth
      in
      (match
         Server_account_dashboard_bridge.board_reader_of
           ~state:admin_auth.Server_account_dashboard_bridge.state
           admin_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id; owned_keeper_ids } ->
         Alcotest.(check string)
           "board reader actor matches Admin user_id"
           (User_id.to_string (user_of t admin))
           actor_id;
         Alcotest.(check (list string)) "Admin owns no keepers" [] owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "multi-account Admin must never get Operator board access");
      (match
         Server_account_dashboard_bridge.board_reader_of
           ~state:member_auth.Server_account_dashboard_bridge.state
           member_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id; owned_keeper_ids } ->
         Alcotest.(check string) "Worker board actor matches" (User_id.to_string member_uid) actor_id;
         Alcotest.(check (list string))
           "Worker owns member-owned-keeper"
           [ "member-owned-keeper" ]
           owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "multi-account Worker must get Workspace_member board access");
      (* Per-principal SSE visibility filtering (P1-2) *)
      let keeper_about name =
        match Engine_name.of_string name with
        | Ok engine_name -> Masc.Sse.About.Keeper engine_name
        | Error err -> Alcotest.fail (Authz_id.error_to_string err)
      in
      let check_sse label ~about ~admin_sees ~worker_sees payload =
        Alcotest.(check bool)
          (label ^ " (Admin)")
          admin_sees
          (Server_account_dashboard_bridge.observer_event_visible_to
             ~state:admin_auth.Server_account_dashboard_bridge.state
             admin_auth.Server_account_dashboard_bridge.caller
             ~about
             payload);
        Alcotest.(check bool)
          (label ^ " (Worker owner)")
          worker_sees
          (Server_account_dashboard_bridge.observer_event_visible_to
             ~state:member_auth.Server_account_dashboard_bridge.state
             member_auth.Server_account_dashboard_bridge.caller
             ~about
             payload)
      in
      check_sse
        "private keeper_chat_operation_event"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "keeper_chat_operation_event"
           ; "name", `String "member-owned-keeper"
           ]);
      check_sse
        "private keeper_chat_appended"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc [ "type", `String "keeper_chat_appended"; "name", `String "member-owned-keeper" ]);
      check_sse
        "private keeper_turn_preview_changed"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "keeper_turn_preview_changed"
           ; "name", `String "member-owned-keeper"
           ; "observation", `Assoc
               [ "owner_key", `String "observation-key"
               ; "preview", `Assoc [ "text_tail", `String "private preview" ]
               ]
           ]);
      check_sse
        "a person's Keeper turn progress is owner-only"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String Server_preview_keeper_turn_progress.changed_event
           ; "name", `String "member-owned-keeper"
           ; "activity", `String "streaming"
           ; "text_tail", `String "private answer"
           ]);
      check_sse
        "operator_snapshot is Admin-only"
        ~about:Masc.Sse.About.Operators
        ~admin_sees:true
        ~worker_sees:false
        (`Assoc [ "type", `String "operator_snapshot" ]);
      check_sse
        "lane_addons operator visibility"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:false
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "lane_addons"
           ; "visibility", `Assoc [ "kind", `String "operator" ]
           ]);
      check_sse
        "lane_addons shared visibility"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:true
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "lane_addons"
           ; "visibility", `Assoc [ "kind", `String "shared" ]
           ]);
      check_sse
        "patchbay dataset reaches every reader"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:true
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "patchbay"
           ; "ts_unix", `Float 1_700_000_200.0
           ]);
      check_sse
        "shared tui_v2_dataset_changed"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:true
        (`Assoc [ "type", `String "tui_v2_dataset_changed"; "dataset", `String "wiki" ]);
      check_sse
        "approval:pending reaches the Keeper's readers"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "approval:pending"
           ; "keeper_name", `String "member-owned-keeper"
           ; "input", `Assoc [ "secret", `String "hidden" ]
           ]);
      check_sse
        "keeper_tool_call is owner-only"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "keeper_tool_call"
           ; "keeper_name", `String "member-owned-keeper"
           ]);
      (* RFC keeper-events-reach-their-readers §6-2: the owner now reads the
         Keeper's state events and agent_core events the name lists left out. *)
      List.iter
        (fun (label, payload) ->
          check_sse label ~about:(keeper_about "member-owned-keeper") ~admin_sees:false
            ~worker_sees:true payload)
        [ ( "keeper_row_changed reaches the Keeper's readers"
          , `Assoc [ "type", `String "keeper_row_changed"; "name", `String "member-owned-keeper" ] )
        ; ( "fusion_run_status reaches the Keeper's readers"
          , `Assoc
              [ "type", `String "fusion_run_status"
              ; "keeper", `String "member-owned-keeper"
              ; "summary", `String "private fusion answer"
              ] )
        ; ( "a Keeper-scoped dataset change reaches the Keeper's readers"
          , `Assoc
              [ "type", `String "workspace_dataset_changed"
              ; "dataset", `String "keeper_metrics"
              ; "keeper", `String "member-owned-keeper"
              ] )
        ; ( "an agent_core event reaches the Keeper's readers"
          , `Assoc
              [ "type", `String "agent_core:tool_called"
              ; "agent_name", `String "member-owned-keeper"
              ] )
        ];
      check_sse
        "runtime_param_changed reaches Admin sessions alone"
        ~about:Masc.Sse.About.Operators
        ~admin_sees:true
        ~worker_sees:false
        (`Assoc [ "type", `String "runtime_param_changed"; "param_key", `String "turn.timeout" ]);
      (* D4 / #55931: lane_addons keeper visibility for a Person Keeper is Owner-only (Admin denied). *)
      check_sse
        "lane_addons Person keeper visibility is Owner-only"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "lane_addons"
           ; "visibility", `Assoc [ "kind", `String "keeper"; "keeper", `String "member-owned-keeper" ]
           ]);
      (* Register an Operator Keeper and check dual-ownership (#55931 / D4) across memory,
         sandbox, board_reader_of, lane_addons, and private SSE events. *)
      let op_engine =
        match Engine_name.of_string "op-fleet-keeper" with
        | Ok name -> name
        | Error err -> Alcotest.fail (Authz_id.error_to_string err)
      in
      (match Authz_keeper.register_operator t.routes.R.zone ~author:Authz_records.Author.Local_operator op_engine with
       | Ok () -> ()
       | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
      let peers browser ?(headers = []) () =
        send browser router ~meth:"GET"
          ~path:Server_account_dashboard_bridge.direct_request_peers_path ~headers
      in
      Alcotest.(check int) "anonymous direct request peers are denied" 401
        (peers (fresh_browser ()) ()).status;
      Alcotest.(check int) "service credentials cannot discover private peers" 403
        (peers (fresh_browser ()) ~headers:svc_headers ()).status;
      let check_peers label expected reply =
        Alcotest.(check int) label 200 reply.status;
        Alcotest.(check (option string)) "private peers do not enter a browser cache"
          (Some "private, no-store") (List.assoc_opt "cache-control" reply.headers);
        Alcotest.(check bool) "peer response contains only the schema and private Keeper names"
          true (Yojson.Safe.from_string reply.body =
            `Assoc
              [ "schema", `String "masc.keeper_direct_request_peers.v1"
              ; "keepers", `List (List.map (fun name -> `String name) expected)
              ])
      in
      check_peers "owner lists only their Person Keeper" [ "member-owned-keeper" ]
        (peers a_member ());
      check_peers "Admin session lists only authorized Operator Keepers" [ "op-fleet-keeper" ]
        (peers admin ());
      check_peers "Admin PAT cannot list Operator Keepers" []
        (peers (fresh_browser ()) ~headers:pat_headers ());
      let trusted_with_op =
        match Z.read t.routes.R.zone with
        | Ok trusted -> trusted
        | Error uncertain -> Alcotest.fail (Z.uncertain_detail uncertain)
      in
      let state_with_op = (trusted_with_op :> Z.snapshot).Z.state in
      Alcotest.(check bool)
        "Admin can read Operator keeper memory"
        true
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Worker cannot read Operator keeper memory"
        false
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           member_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Admin DENIED Person keeper memory (D4)"
        false
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~keeper:"member-owned-keeper");
      Alcotest.(check bool)
        "Admin can read BOTH Operator and Person keeper sandbox (D4)"
        true
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper"
         && Server_account_dashboard_bridge.can_read_keeper_sandbox
              ~state:state_with_op
              admin_auth.Server_account_dashboard_bridge.caller
              ~keeper:"member-owned-keeper");
      Alcotest.(check bool)
        "Worker DENIED Operator keeper sandbox"
        false
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           member_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Operator keeper private SSE visible to Admin and hidden from Worker"
        true
        (Server_account_dashboard_bridge.observer_event_visible_to
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~about:(keeper_about "op-fleet-keeper")
           (`Assoc [ "type", `String "keeper_chat_appended"; "name", `String "op-fleet-keeper" ])
         && not
              (Server_account_dashboard_bridge.observer_event_visible_to
                 ~state:state_with_op
                 member_auth.Server_account_dashboard_bridge.caller
                 ~about:(keeper_about "op-fleet-keeper")
                 (`Assoc [ "type", `String "keeper_chat_appended"; "name", `String "op-fleet-keeper" ])));
      (match
         Server_account_dashboard_bridge.board_reader_of
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id = _; owned_keeper_ids } ->
         Alcotest.(check (list string))
           "Admin Workspace_member includes Operator keepers and NEVER another person's keeper"
           [ "op-fleet-keeper" ]
           owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "Admin must remain Workspace_member");
      (* Security invariant: Admin PAT never grants Admin privileges (Operator Keeper memory,
         Operator/foreign-Person Keeper sandbox, Operator Keeper board membership, or operator SSE). *)
      let admin_pat_req =
        { Masc.Auth_gate.credentials =
            { Authz_credential_presentation.authorization = [ "Bearer " ^ read_pat ]
            ; internal_token = []
            ; session_cookies = []
            ; query_credential = false
            }
        ; method_ = Q.Safe
        ; origin = Q.No_origin
        ; csrf = None
        }
      in
      let admin_pat_auth =
        match
          Server_account_dashboard_bridge.authorize
            trusted_with_op
            ~now_ms:start_ms
            Server_account_dashboard_bridge.Workspace_read
            admin_pat_req
        with
        | Error answer -> Alcotest.failf "Admin PAT Workspace_read refused: %s" answer.R.body
        | Ok auth -> auth
      in
      Alcotest.(check bool)
        "Admin PAT DENIED Operator keeper memory"
        false
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Admin PAT DENIED Operator keeper sandbox"
        false
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Admin PAT DENIED foreign Person keeper sandbox"
        false
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~keeper:"member-owned-keeper");
      Alcotest.(check bool)
        "Admin PAT DENIED operator lane_addons SSE visibility"
        false
        (Server_account_dashboard_bridge.observer_event_visible_to
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~about:Masc.Sse.About.Workspace
           (`Assoc
              [ "type", `String "workspace_dataset_changed"
              ; "dataset", `String "lane_addons"
              ; "visibility", `Assoc [ "kind", `String "operator" ]
              ]));
      (match
         Server_account_dashboard_bridge.board_reader_of
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id = _; owned_keeper_ids } ->
         Alcotest.(check (list string))
           "Admin PAT Workspace_member must NOT include Operator keepers"
           []
           owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "Admin PAT must remain Workspace_member");
      check_sse
        "unknown SSE event fails closed"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:false
        ~worker_sees:false
        (`Assoc [ "type", `String "future_unclassified_event" ]);
      (* P1 board SSE privacy: raw notifications/board payloads (especially post_kind = Direct
         with title + 200-byte content preview, and comments/votes lacking audience metadata)
         must NEVER pass verbatim; project_observer_event redacts them to opaque board_changed. *)
      let direct_board_payload =
        `Assoc
          [ "jsonrpc", `String "2.0"
          ; "method", `String "notifications/board"
          ; ( "params"
            , `Assoc
                [ "type", `String "post_created"
                ; "event_type", `String "post.created"
                ; "post_id", `String "direct-secret-post-99"
                ; "author", `String "alice-author"
                ; "title", `String "Secret Direct Title"
                ; "content", `String "Top-secret direct preview that must never leak"
                ; "post_kind", `String "direct"
                ] )
          ]
      in
      let comment_board_payload =
        `Assoc
          [ "jsonrpc", `String "2.0"
          ; "method", `String "notifications/board"
          ; ( "params"
            , `Assoc
                [ "type", `String "comment_added"
                ; "event_type", `String "comment.created"
                ; "post_id", `String "direct-secret-post-99"
                ; "comment_id", `String "comment-77"
                ; "author", `String "alice-author"
                ] )
          ]
      in
      let opaque_board_payload =
        `Assoc
          [ "jsonrpc", `String "2.0"
          ; "method", `String "notifications/board"
          ; ( "params"
            , `Assoc [ "type", `String "board_changed"; "event_type", `String "board.changed" ] )
          ]
      in
      check_sse "raw Direct notifications/board is blocked fail-closed" ~about:Masc.Sse.About.Workspace ~admin_sees:false ~worker_sees:false direct_board_payload;
      check_sse "raw comment_added notifications/board is blocked fail-closed" ~about:Masc.Sse.About.Workspace ~admin_sees:false ~worker_sees:false comment_board_payload;
      check_sse "already-opaque board_changed is visible" ~about:Masc.Sse.About.Workspace ~admin_sees:true ~worker_sees:true opaque_board_payload;
      List.iter
        (fun (label, (auth : Server_account_dashboard_bridge.authorized)) ->
          match
            Server_account_dashboard_bridge.project_observer_event
              ~state:auth.state
              auth.caller
              ~about:Masc.Sse.About.Workspace
              ~event_id:42
              ~frame:"raw-direct-frame-must-not-escape"
              ~payload:direct_board_payload
          with
          | None -> Alcotest.failf "%s: expected opaque board_changed invalidation frame" label
          | Some projected ->
            Alcotest.(check bool) (label ^ " preserves SSE event id") true (contains ~sub:"id: 42\n" projected);
            Alcotest.(check bool) (label ^ " emits opaque board_changed") true (contains ~sub:"board_changed" projected);
            Alcotest.(check bool) (label ^ " emits opaque board.changed") true (contains ~sub:"board.changed" projected);
            List.iter
              (fun secret ->
                Alcotest.(check bool)
                  (Printf.sprintf "%s does not leak %S" label secret)
                  false
                  (contains ~sub:secret projected))
              [ "Secret Direct Title"
              ; "Top-secret direct preview"
              ; "direct-secret-post-99"
              ; "alice-author"
              ; "\"direct\""
              ; "raw-direct-frame-must-not-escape"
              ])
        [ "Admin", admin_auth; "Worker", member_auth ];
      Alcotest.(check (option string))
        "project_observer_event drops unowned private keeper chat frame for Admin"
        None
        (Server_account_dashboard_bridge.project_observer_event
           ~state:admin_auth.state
           admin_auth.caller
           ~about:(keeper_about "member-owned-keeper")
           ~event_id:43
           ~frame:"id: 43\ndata: {}\n\n"
           ~payload:
             (`Assoc
                [ "type", `String "keeper_chat_operation_event"
                ; "name", `String "member-owned-keeper"
                ]));
      Alcotest.(check (option string))
        "project_observer_event forwards owned private keeper chat frame for owner Worker"
        (Some "id: 43\ndata: {}\n\n")
        (Server_account_dashboard_bridge.project_observer_event
           ~state:member_auth.state
           member_auth.caller
           ~about:(keeper_about "member-owned-keeper")
           ~event_id:43
           ~frame:"id: 43\ndata: {}\n\n"
           ~payload:
             (`Assoc
                [ "type", `String "keeper_chat_operation_event"
                ; "name", `String "member-owned-keeper"
                ]));
      (* Single-user header/query sanitizer check (P1-3) *)
      let dirty_req =
        Httpun.Request.create
          ~headers:
            (Httpun.Headers.of_list
               [ "Authorization", "Bearer fixture-token"
               ; "Cookie", Q.session_cookie ^ "=abc"
               ; "X-Masc-Agent", "spoofed"
               ; "X-Masc-Internal-Token", "fixture-internal"
               ; "Accept-Encoding", "gzip"
               ])
          `GET
          "/api/v1/dashboard/workspace?light=true&me=spoof&agent=spoof&token=leak"
      in
      let clean_req = Server_account_dashboard_bridge.strip_single_user_auth_headers dirty_req in
      Alcotest.(check (option string))
        "Authorization stripped"
        None
        (Httpun.Headers.get clean_req.Httpun.Request.headers "authorization");
      Alcotest.(check (option string))
        "Cookie stripped"
        None
        (Httpun.Headers.get clean_req.Httpun.Request.headers "cookie");
      Alcotest.(check (option string))
        "X-Masc-Agent stripped"
        None
        (Httpun.Headers.get clean_req.Httpun.Request.headers "x-masc-agent");
      Alcotest.(check (option string))
        "Accept-Encoding preserved"
        (Some "gzip")
        (Httpun.Headers.get clean_req.Httpun.Request.headers "accept-encoding");
      Alcotest.(check string)
        "spoofed query params stripped, light=true kept"
        "/api/v1/dashboard/workspace?light=true"
        clean_req.Httpun.Request.target;
      (* The path is carried over as received. A rebuild through Uri decoded the
         escapes of unreserved characters, so a handler read a route the router
         had not matched. *)
      List.iter
        (fun path ->
          Alcotest.(check string)
            ("path kept as received: " ^ path)
            (path ^ "?light=true")
            (Server_account_dashboard_bridge.strip_single_user_auth_headers
               (Httpun.Request.create `GET (path ^ "?token=leak&light=true")))
              .Httpun.Request.target)
        [ "/api/v1/keepers/keeper-1/%63onfig"
        ; "/api/v1/keepers/keeper-1/c%6Fnfig"
        ; "/api/v1/keepers//keeper-1/chat/operations"
        ; "/api/v1/keepers/%20/keeper-1/chat/events"
        ; "/api/v1/keepers/%ed%95%9c/config"
        ];
      (* SSE session revocation check: disabling Worker immediately fails re-auth *)
      let disabled =
        send
          admin
          router
          ~meth:"POST"
          ~path:("/api/v1/auth/members/" ^ User_id.to_string member_uid ^ "/disable")
          ~headers:(changing ~csrf:admin_csrf ())
      in
      Alcotest.(check int) ("disable Worker: " ^ disabled.body) 200 disabled.status;
      let trusted_after =
        match Z.read t.routes.R.zone with
        | Ok trusted -> trusted
        | Error uncertain -> Alcotest.fail (Z.uncertain_detail uncertain)
      in
      match
        Server_account_dashboard_bridge.authorize
          trusted_after
          ~now_ms:start_ms
          Server_account_dashboard_bridge.Browser_observer_sse
          (sse_req_of a_member)
      with
      | Ok _ -> Alcotest.fail "disabled Worker SSE session must fail re-authorization"
      | Error answer ->
        Alcotest.(check bool)
          "disabled Worker SSE session rejected with 401/403"
          true
          (let code = R.status_code answer.R.status in
           code = 401 || code = 403))))
;;

let account_observer_retires_with_workspace () =
  with_installation (fun t ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let clock = Eio.Stdenv.clock t.env in
      let router =
        Server_account_dashboard_bridge.add_routes
          ~sw ~clock ~login:t.routes
          ~engine_state:(fun () -> Some state) t.router
      in
      let admin = fresh_browser () in
      Alcotest.(check int) "Admin signs in" 200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:501).status;
      let open_observer ~headers =
        let headers = ("Origin", same_origin) :: cookie_headers admin @ headers in
        let output, drain =
          open_exchange ~authority router ~meth:"GET" ~path:"/api/v1/auth/events"
            ~headers ~body:""
        in
        Alcotest.(check bool) "observer stays open at admission" false (drain ());
        let reply = parse (Buffer.contents output) in
        Alcotest.(check int) "signed-in observer is admitted" 200 reply.status;
        let handshake =
          match Sse_wire.decode_observer_response reply.headers with
          | Ok handshake -> handshake
          | Error detail -> Alcotest.fail detail
        in
        Alcotest.(check bool)
          "non-empty observer instance_id"
          true
          (String.trim handshake.instance_id <> "");
        (match Sse_wire.decode_observer_identity reply.headers with
         | Ok (Some { Sse_wire.version; _ }) ->
           Alcotest.(check string)
             "observer identity advertises Build_version"
             Build_version.current
             version
         | Ok None -> Alcotest.fail "observer response missing identity headers"
         | Error detail -> Alcotest.failf "observer identity headers invalid: %s" detail);
        handshake, output, drain
      in
      let replace_workspace () =
        match Masc.Mcp_server.set_workspace_config state (Masc.Mcp_server.workspace_config state) with
        | Ok () -> ()
        | Error _ -> Alcotest.fail "same-path workspace replacement failed"
      in
      let await_close drain =
        Eio.Time.with_timeout_exn clock 2. (fun () ->
          let rec wait () =
            if not (drain ()) then (Eio.Fiber.yield (); wait ())
          in
          wait ())
      in
      let first, _, close_first = open_observer ~headers:[] in
      Alcotest.(check bool) "new session starts fresh" true (first.replay = Sse_wire.Fresh);
      let cursor : Sse_wire.observer_cursor =
        { instance_id = first.instance_id; event_id = Masc.Sse.current_id () }
      in
      let marker = "account-observer-resumed-event" in
      Masc.Sse.broadcast_to ~about:Masc.Sse.About.Workspace (Masc.Sse.Instance_observers first.instance_id)
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "goals"
           ; "marker", `String marker
           ]);
      let headers = Sse_wire.observer_cursor_headers (Some cursor) in
      let resumed, output, close_resumed = open_observer ~headers in
      Alcotest.(check bool) "matching cursor resumes" true (resumed.replay = Sse_wire.Resumed);
      let await_frame output drain marker =
        Eio.Time.with_timeout_exn clock 2. (fun () ->
          let rec wait () =
            ignore (drain () : bool);
            if not (contains ~sub:marker (Buffer.contents output)) then
              (Eio.Fiber.yield (); wait ())
          in
          wait ())
      in
      await_frame output close_resumed marker;
      let unscoped, reset_output, close_unscoped =
        open_observer ~headers:[ "Last-Event-ID", string_of_int cursor.event_id ]
      in
      Alcotest.(check bool) "an event ID alone requires a refresh" true
        (unscoped.replay = Sse_wire.Reset Sse_wire.Unscoped_cursor);
      await_frame reset_output close_unscoped "observer_resync_required";
      Alcotest.(check bool) "no unscoped replay" false
        (contains ~sub:marker (Buffer.contents reset_output));
      replace_workspace ();
      await_close close_first;
      await_close close_resumed;
      await_close close_unscoped;
      let changed, _, close_changed = open_observer ~headers in
      Alcotest.(check bool) "old workspace cursor resets" true
        (changed.replay = Sse_wire.Reset Sse_wire.Instance_changed);
      Alcotest.(check bool) "replacement has its own instance" false
        (String.equal first.instance_id changed.instance_id);
      replace_workspace ();
      await_close close_changed))
;;

(* The dashboard resumes its first observer stream from the position a
   signed-in who-am-I answer carries. A change published between that answer
   and the stream reaches the stream as a replay, so the reads the dashboard
   sends after the answer need not run again. *)
let whoami_carries_the_observer_position () =
  with_installation (fun t ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let clock = Eio.Stdenv.clock t.env in
      let engine_state () = Some state in
      let router =
        t.router
        |> Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
             ~observer_cursor:(Server_account_dashboard_bridge.observer_cursor ~engine_state)
        |> Server_account_dashboard_bridge.add_routes ~sw ~clock ~login:t.routes ~engine_state
      in
      let header name (reply : reply) = List.assoc_opt name reply.headers in
      let refused = send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/auth/whoami" in
      Alcotest.(check int) "a signed-out who-am-I is refused" 401 refused.status;
      Alcotest.(check (option string)) "a refused answer carries no position" None
        (header Sse_wire.instance_header refused);
      let admin = fresh_browser () in
      Alcotest.(check int) "Admin signs in" 200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:503).status;
      let answer = send admin router ~meth:"GET" ~path:"/api/v1/auth/whoami" in
      Alcotest.(check int) "who-am-I" 200 answer.status;
      let cursor : Sse_wire.observer_cursor =
        match header Sse_wire.instance_header answer, header "last-event-id" answer with
        | Some instance_id, Some event_id ->
          (match int_of_string_opt event_id with
           | Some event_id -> { instance_id; event_id }
           | None -> Alcotest.failf "the event id %S is not a number" event_id)
        | None, (Some _ | None) | Some _, None ->
          Alcotest.failf "who-am-I carries no position: %S" answer.body
      in
      (* A token cannot open the stream, so its answer carries no position. *)
      let issued =
        send admin router ~meth:"POST" ~path:"/api/v1/auth/pats"
          ~headers:(("Content-Type", "application/json") :: changing ~csrf:(csrf_of t admin) ())
          ~body:
            {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
      in
      Alcotest.(check int) ("issue a PAT: " ^ issued.body) 200 issued.status;
      let token =
        match member "token" issued with
        | Some (`String token) -> token
        | Some _ | None -> Alcotest.failf "no PAT token in %S" issued.body
      in
      let by_token =
        send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/auth/whoami"
          ~headers:[ "Authorization", "Bearer " ^ token ]
      in
      Alcotest.(check int) "who-am-I by token" 200 by_token.status;
      Alcotest.(check (option string)) "a token's answer carries no position" None
        (header Sse_wire.instance_header by_token);
      let marker = "whoami-position-replayed-event" in
      Masc.Sse.broadcast_to ~about:Masc.Sse.About.Workspace
        (Masc.Sse.Instance_observers cursor.instance_id)
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "goals"
           ; "marker", `String marker
           ]);
      let headers =
        ("Origin", same_origin) :: cookie_headers admin
        @ Sse_wire.observer_cursor_headers (Some cursor)
      in
      let output, drain =
        open_exchange ~authority router ~meth:"GET" ~path:"/api/v1/auth/events" ~headers
          ~body:""
      in
      Alcotest.(check bool) "the stream stays open" false (drain ());
      let reply = parse (Buffer.contents output) in
      Alcotest.(check int) "the stream is admitted" 200 reply.status;
      (match Sse_wire.decode_observer_response reply.headers with
       | Ok handshake ->
         Alcotest.(check bool) "the stream resumes from the position" true
           (handshake.replay = Sse_wire.Resumed)
       | Error detail -> Alcotest.fail detail);
      Eio.Time.with_timeout_exn clock 2. (fun () ->
        let rec wait () =
          ignore (drain () : bool);
          if not (contains ~sub:marker (Buffer.contents output)) then
            (Eio.Fiber.yield (); wait ())
        in
        wait ());
      (* Replacing the workspace retires the stream, so the switch can end. *)
      (match Masc.Mcp_server.set_workspace_config state (Masc.Mcp_server.workspace_config state) with
       | Ok () -> ()
       | Error _ -> Alcotest.fail "same-path workspace replacement failed");
      Eio.Time.with_timeout_exn clock 2. (fun () ->
        let rec wait () = if not (drain ()) then (Eio.Fiber.yield (); wait ()) in
        wait ())))
;;

(* The account observer stream carries a Keeper's events to that Keeper's
   readers, Operators events and run registry changes to Admins, live and
   again after a reconnect with the stream's cursor. Each event comes from the
   producer that sends it in production. *)
let account_observer_events_reach_only_their_readers () =
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock t.env in
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      with_unified_router ~t ~sw ~state (fun router ->
        (* An Admin, the owner of a Person Keeper and another Member. *)
        let admin = fresh_browser () in
        Alcotest.(check int)
          "Admin signs in"
          200
          (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:1101).status;
        let admin_csrf = csrf_of t admin in
        let (_ : string) =
          registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":1102}|})
        in
        let (_ : string) =
          registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":1103}|})
        in
        let owner = fresh_browser () in
        Alcotest.(check int) "the owner joins" 200 (sign_in t owner ~user_id:1102).status;
        let other = fresh_browser () in
        Alcotest.(check int) "another Member joins" 200 (sign_in t other ~user_id:1103).status;
        let owned_name = "kp-observer-topic-owned" and fleet_name = "op-observer-topic-fleet" in
        let owner_uid = user_of t owner in
        (match
           Z.commit
             t.routes.R.zone
             { Z.author = Authz_records.Author.Authenticated (Principal.Human owner_uid)
             ; kind = Authz_record.Kind.Keeper
             ; body =
                 get_ok
                   (Authz_keeper_event.to_body
                      (Authz_keeper_event.Made
                         { keeper_id = get_ok (Keeper_id.of_string "observer-topic-owned")
                         ; user_id = owner_uid
                         ; engine_name = get_ok (Engine_name.of_string owned_name)
                         ; policy_id = get_ok (Policy_id.of_string "observer-topic-policy")
                         ; turn_scope = Authorization_scope.all
                         }))
             }
         with
         | Ok (_ : Z.committed) -> ()
         | Error err -> Alcotest.failf "keeper commit failed: %s" (Z.error_detail err));
        (match
           Authz_keeper.register_operator
             t.routes.R.zone
             ~author:Authz_records.Author.Local_operator
             (get_ok (Engine_name.of_string fleet_name))
         with
         | Ok () -> ()
         | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
        (* A runtime parameter of this test alone: changing it runs no effect. *)
        let param_key = "test.account_observer_topic" in
        let (_ : string Runtime_params.param) =
          Runtime_params.register
            ~key:param_key
            ~default:(fun () -> "unset")
            ~validate:(fun (_ : string) -> Ok ())
            ~serialize:(fun value -> `String value)
            ~deserialize:(function
              | `String value -> Ok value
              | _ -> Error "expected a string")
            ()
        in
        let open_observer ~label ?(headers = []) browser =
          let output, drain =
            open_exchange
              ~authority
              router
              ~meth:"GET"
              ~path:Server_account_dashboard_bridge.observer_events_path
              ~headers:((("Origin", same_origin) :: cookie_headers browser) @ headers)
              ~body:""
          in
          Alcotest.(check bool) (label ^ " stays open") false (drain ());
          let reply = parse (Buffer.contents output) in
          Alcotest.(check int) (label ^ " is admitted") 200 reply.status;
          match Sse_wire.decode_observer_response reply.headers with
          | Ok (handshake : Sse_wire.observer_handshake) -> label, handshake, output, drain
          | Error detail -> Alcotest.failf "%s handshake: %s" label detail
        in
        let streams =
          [ `Owner, owner, open_observer ~label:"owner" owner
          ; `Other, other, open_observer ~label:"other Member" other
          ; `Admin, admin, open_observer ~label:"Admin" admin
          ]
        in
        let await (label, _, output, drain) marker =
          match
            Eio.Time.with_timeout clock 10.0 (fun () ->
              let rec wait () =
                ignore (drain () : bool);
                if contains ~sub:marker (Buffer.contents output) then Ok ()
                else (
                  Eio.Fiber.yield ();
                  wait ())
              in
              wait ())
          with
          | Ok () -> ()
          | Error `Timeout -> Alcotest.failf "%s never received %s" label marker
        in
        let rec frames text =
          match split_once ~on:"\n\n" text with
          | None -> [ text ]
          | Some (frame, rest) -> frame :: frames rest
        in
        let saw (_, _, output, _) parts =
          List.exists
            (fun frame -> List.for_all (fun sub -> contains ~sub frame) parts)
            (frames (Buffer.contents output))
        in
        (* The events, each from the producer that sends it in production. *)
        let cursor_id = Masc.Sse.current_id () in
        Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:owned_name ();
        Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:fleet_name ();
        let admin_posts path body =
          let reply =
            send
              admin
              router
              ~meth:"POST"
              ~path
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:(Yojson.Safe.to_string body)
          in
          Alcotest.(check int) (path ^ ": " ^ reply.body) 200 reply.status
        in
        admin_posts
          "/api/v1/runtime/params/set"
          (`Assoc [ "param_key", `String param_key; "value", `String "changed" ]);
        admin_posts "/api/v1/runtime/params/clear" (`Assoc [ "param_key", `String param_key ]);
        (* A run registry announces a change through the observers boot
           installs; registering a run raises it. Only the run list's reader,
           an Admin, receives it (Quotas RFC D13). *)
        let previous_run_observers =
          ( Atomic.get Masc.Verification_run_registry.change_observer_fn
          , Atomic.get Masc.Goal_verification_run_registry.change_observer_fn
          , Atomic.get Masc.Exact_lane_run_registry.change_observer_fn )
        in
        Fun.protect
          ~finally:(fun () ->
            let verification, goal, exact = previous_run_observers in
            Atomic.set Masc.Verification_run_registry.change_observer_fn verification;
            Atomic.set Masc.Goal_verification_run_registry.change_observer_fn goal;
            Atomic.set Masc.Exact_lane_run_registry.change_observer_fn exact)
          (fun () ->
            Server_runtime_bootstrap.install_run_change_broadcasts ();
            Masc.Exact_lane_run_registry.register_running
              (Masc.Exact_lane_run_registry.create ())
              ~run_id:"observer-topic-librarian-run"
              ~lane:Masc.Exact_lane_run_registry.Librarian
              ~actor:owned_name
              ~started_at:1_700_000_000.
              ~input:(Masc.Exact_lane_run_registry.Exact_input (`Assoc [])));
        let after_events = "account-observer-topic-after-events" in
        Masc.Sse.broadcast_to
          ~about:Masc.Sse.About.Workspace
          Masc.Sse.Observers
          (`Assoc
             [ "type", `String "workspace_dataset_changed"
             ; "dataset", `String "goals"
             ; "marker", `String after_events
             ]);
        (* Setting and clearing a runtime parameter each send an Operators event. *)
        Alcotest.(check (list string))
          "both runtime parameter changes are Operators events"
          [ "operators"; "operators" ]
          (Masc.Sse.get_events_after_for_test cursor_id
           |> List.filter_map (fun (delivery : Masc.Sse.delivery) ->
             match delivery.payload, delivery.audience with
             | `Assoc fields, Masc.Sse.Broadcast_audience { about; target = _ }
               when List.assoc_opt "type" fields = Some (`String "runtime_param_changed")
                    && List.assoc_opt "param_key" fields = Some (`String param_key) ->
               Some
                 (match about with
                  | Masc.Sse.About.Operators -> "operators"
                  | Masc.Sse.About.Workspace -> "workspace"
                  | Masc.Sse.About.Keeper _ -> "keeper")
             | _ -> None));
        let check_reads who ((label, _, _, _) as stream) =
          await stream after_events;
          let reads event parts ~expected =
            Alcotest.(check bool) (Printf.sprintf "%s: %s" label event) expected (saw stream parts)
          in
          reads
            "the owner's Keeper chat row"
            [ "keeper_chat_appended"; owned_name ]
            ~expected:
              (match who with
               | `Owner -> true
               | `Other | `Admin -> false);
          reads
            "the Operator Keeper's chat row"
            [ "keeper_chat_appended"; fleet_name ]
            ~expected:
              (match who with
               | `Admin -> true
               | `Owner | `Other -> false);
          reads
            "the runtime parameter changes"
            [ "runtime_param_changed"; param_key ]
            ~expected:
              (match who with
               | `Admin -> true
               | `Owner | `Other -> false);
          reads
            "the Exact lane run change"
            [ "internal_agent_runs_changed"; "exact_lane" ]
            ~expected:
              (match who with
               | `Admin -> true
               | `Owner | `Other -> false)
        in
        List.iter (fun (who, _, stream) -> check_reads who stream) streams;
        (* Each reader comes back with its cursor and reads the same again. *)
        List.iter
          (fun (who, browser, (label, (handshake : Sse_wire.observer_handshake), _, _)) ->
            let cursor : Sse_wire.observer_cursor =
              { instance_id = handshake.instance_id; event_id = cursor_id }
            in
            let ((_, (resumed : Sse_wire.observer_handshake), _, _) as stream) =
              open_observer
                ~label:(label ^ " after reconnecting")
                ~headers:(Sse_wire.observer_cursor_headers (Some cursor))
                browser
            in
            Alcotest.(check bool)
              (label ^ " resumes from its cursor")
              true
              (resumed.replay = Sse_wire.Resumed);
            check_reads who stream)
          streams)))
;;

let dashboard_bridge_live_engine_regressions () =
  with_installation (fun t ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      with_unified_router ~t ~sw ~state (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:501).status;
      let admin_csrf = csrf_of t admin in
      let pat_reply =
        send
          admin
          router
          ~meth:"POST"
          ~path:"/api/v1/auth/pats"
          ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
          ~body:
            {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
      in
      Alcotest.(check int) ("issue PAT: " ^ pat_reply.body) 200 pat_reply.status;
      let read_pat =
        match member "token" pat_reply with
        | Some (`String tok) -> tok
        | _ -> Alcotest.failf "no PAT token in %S" pat_reply.body
      in
      (* P1-1: Cookie-authenticated Admin calling POST /api/v1/operator/action and
         /api/v1/operator/confirm WITHOUT X-Masc-Agent or Bearer must NOT fail with
         "operator request actor is required". *)
      List.iter
        (fun path ->
          let reply =
            send
              admin
              router
              ~meth:"POST"
              ~path
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:{|{}|}
          in
          Alcotest.(check bool)
            (path ^ " does not reject cookie-Admin for missing single-user actor header: " ^ reply.body)
            false
            (contains ~sub:"operator request actor is required" reply.body))
        [ "/api/v1/operator/action"; "/api/v1/operator/confirm" ];
      (* P1-3: GET /api/v1/dashboard/bootstrap with Admin cookie AND with Read_state PAT
         must omit single-user shell.auth projection (no token_valid=false / token_invalid). *)
      let check_bootstrap label reply =
        Alcotest.(check int) (label ^ ": " ^ reply.body) 200 reply.status;
        match member "shell" reply with
        | Some (`Assoc shell_fields) ->
          Alcotest.(check bool)
            (label ^ " omits single-user shell.auth")
            false
            (List.mem_assoc "auth" shell_fields);
          Alcotest.(check bool)
            (label ^ " has no single-user token_invalid")
            false
            (contains ~sub:"token_invalid" reply.body)
        | _ -> Alcotest.failf "%s: missing shell object in %S" label reply.body
      in
      check_bootstrap
        "cookie bootstrap"
        (send admin router ~meth:"GET" ~path:"/api/v1/dashboard/bootstrap");
      check_bootstrap
        "PAT bootstrap"
        (send
           (fresh_browser ())
           router
           ~meth:"GET"
           ~path:"/api/v1/dashboard/bootstrap"
           ~headers:[ "Authorization", "Bearer " ^ read_pat ]);
      (* P2: GET /api/v1/operator and /api/v1/operator/digest bind the Auth_gate Admin
         principal explicitly (ignoring spoofed X-Masc-Agent / ?actor= query params and
         never consulting single-user Server_auth). *)
      let admin_uid_str = User_id.to_string (user_of t admin) in
      List.iter
        (fun path ->
          let reply =
            send
              admin
              router
              ~meth:"GET"
              ~path:(path ^ "?actor=spoofed-actor")
              ~headers:[ "X-Masc-Agent", "spoofed-header-actor" ]
          in
          Alcotest.(check int) (path ^ " returns 200: " ^ reply.body) 200 reply.status;
          Alcotest.(check string)
            (path ^ " binds query.actor to Auth_gate Admin principal")
            (Yojson.Safe.to_string (`String admin_uid_str))
            (Yojson.Safe.to_string (at [ "query"; "actor" ] reply)))
        [ "/api/v1/operator"; "/api/v1/operator/digest" ];
      (* Once engine_state is ready, GET /api/v1/auth/events passes the startup gate and reaches
         Last-Event-ID validation (malformed Last-Event-ID returns 400 rather than 503). *)
      Alcotest.(check int)
        "live engine GET /api/v1/auth/events passes startup gate (malformed Last-Event-ID yields 400)"
        400
        (send
           admin
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:[ "Last-Event-ID", "not-an-int" ])
          .status)))
;;

let browser_operator_broadcast_provenance () =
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
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:None);
      with_unified_router ~t ~sw ~state (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:503).status;
      let actor = User_id.to_string (user_of t admin) in
      let csrf = csrf_of t admin in
      let post path json =
        let reply =
          send admin router ~meth:"POST" ~path
            ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
            ~body:(Yojson.Safe.to_string json)
        in
        Alcotest.(check int) (path ^ ": " ^ reply.body) 200 reply.status;
        reply
      in
      let stage content =
        let reply =
          post "/api/v1/operator/action"
            (`Assoc
               [ "action_type", `String "broadcast"
               ; "actor", `String "a different name in the request body"
               ; "payload", `Assoc [ "message", `String content ]
               ])
        in
        match member "confirm_token" reply with
        | Some (`String token) -> token
        | _ -> Alcotest.failf "no confirm token in %S" reply.body
      in
      let confirm_args token =
        `Assoc [ "confirm_token", `String token; "actor", `String "a different name in the request body" ]
      in
      let assert_origin content expected_origin (result : Yojson.Safe.t) =
        let open Yojson.Safe.Util in
        let request_id = result |> member "result" |> member "result" |> member "request_id" |> to_string in
        match Workspace_broadcast.find_broadcast ~request_id config ~from_agent:actor ~content with
        | Ok (Some delivery) ->
          Alcotest.(check bool) "admitted actor origin survives durable readback" true
            (delivery.sender_origin = Some expected_origin)
        | Ok None -> Alcotest.fail "no committed broadcast for the authenticated operator"
        | Error error -> Alcotest.fail (Masc.Workspace.broadcast_error_to_string error)
      in
      let confirm_in_browser token =
        post "/api/v1/operator/confirm" (confirm_args token)
        |> fun reply -> Yojson.Safe.from_string reply.body
      in
      let current = "confirmed from a signed-in administration session" in
      assert_origin current Masc_domain.Authenticated_operator
        (confirm_in_browser (stage current));
      let legacy = "old staging row with no authenticated person evidence" in
      let token = stage legacy in
      let pending =
        Operator_pending_confirm.raw_pending_confirms config
        |> List.find (fun (entry : Operator_pending_confirm.pending_confirm) ->
          String.equal entry.confirm_token token)
      in
      Operator_pending_confirm.upsert_pending_confirm config
        { pending with actor_source = Workspace_hooks.Other_actor }
      |> get_ok;
      assert_origin legacy Masc_domain.External_request (confirm_in_browser token);
      let via_legacy = "confirmed from the single-user route adapter" in
      let token = stage via_legacy in
      let request =
        Httpun.Request.create
          ~headers:(Httpun.Headers.of_list [ "X-Masc-Agent", actor ])
          `POST "/api/v1/operator/confirm"
      in
      let legacy_result =
        Server_dashboard_http.operator_confirm_http_json ~state ~sw
          ~clock:(Eio.Stdenv.clock t.env) ~authorized_actor:actor request
          ~args:(confirm_args token)
      in
      assert_origin via_legacy Masc_domain.External_request (get_ok legacy_result))))
;;

(* A GIF header the attachment store accepts; the marker keeps records apart. *)
let gif_marked marker = "GIF89a\001\000\001\000\000\000\000;" ^ marker

(* A member of the account server reads what the workspace shares. A Direct
   post and a Keeper's transient frame open only to their readers, and these
   routes write nothing. *)
let a_member_reads_what_the_workspace_shares () =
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
    Fun.protect ~finally:Masc.Board.reset_global_for_test
    @@ fun () ->
    Fun.protect ~finally:Masc.Board_dispatch.reset_for_test
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:None);
      Masc.Board.reset_global_for_test ();
      Masc.Board_dispatch.reset_for_test ();
      let every_name_declared =
        Masc.Recipient_lookup.make (fun candidate ->
          Ok
            (Result.to_option
               (Masc.Board.Agent_id.parse
                  (Masc.Recipient_lookup.Candidate.to_string candidate))))
      in
      Result.get_ok
        (Masc.Board_dispatch.init_jsonl
           ~base_path:(Env_config_core.base_path ())
           ~recipient_lookup:every_name_declared
           ());
      let operator = Masc_board_handlers.Board_access.Operator in
      let create_post ?visibility ?hearth ~title content =
        match
          Masc.Board_dispatch.create_post
            ~author:"author-a"
            ~title
            ~content
            ?visibility
            ?hearth
            ~post_kind:Masc.Board.Human_post
            ()
        with
        | Ok post -> Masc.Board.Post_id.to_string post.Masc.Board.id
        | Error failure ->
          Alcotest.fail (Masc.Board.Post_publication_failure.to_string failure)
      in
      let post_id = create_post ~hearth:"kitchen" ~title:"Shared post" "shared board body" in
      (match
         Masc.Board_dispatch.add_comment
           ~reader:operator
           ~post_id
           ~author:"author-b"
           ~content:"first shared comment"
           ()
       with
       | Ok (_ : Masc.Board.comment) -> ()
       | Error error -> Alcotest.fail (Masc.Board.show_board_error error));
      (* A hearth of its own, so that hearths read by the wrong reader name it. *)
      let direct_id =
        create_post
          ~visibility:Masc.Board.Direct
          ~hearth:"private-hearth"
          ~title:"Direct post"
          "@someone-else a private note"
      in
      (match
         Masc.Board_dispatch.vote
           ~reader:operator
           ~voter:"author-b"
           ~post_id
           ~direction:Masc.Board.Up
       with
       | Ok (_ : int) -> ()
       | Error error -> Alcotest.fail (Masc.Board.show_board_error error));
      let sub_board_id =
        match
          Masc.Board_dispatch.create_sub_board
            ~reader:operator
            ~slug:"announcements"
            ~name:"Announcements"
            ~description:"shared news"
            ~owner:"author-a"
            ()
        with
        | Ok sub_board -> Masc.Board.Sub_board_id.to_string sub_board.Masc.Board.id
        | Error error -> Alcotest.fail (Masc.Board.show_board_error error)
      in
      let artifact_id =
        let request =
          Masc.Published_artifact.request_of_json
            (`Assoc
               [ "title", `String "Shared doc"
               ; "summary", `String "published for the workspace"
               ; "format", `String "markdown"
               ; "content", `String "# Shared doc body"
               ])
          |> Result.get_ok
        in
        match
          Masc.Published_artifact_store.publish ~base_path:t.base ~author:"author-a" request
        with
        | Ok (artifact, _) -> artifact.Masc.Published_artifact.id
        | Error error ->
          Alcotest.fail (Masc.Published_artifact_store.error_message error)
      in
      let corrupt_id = "artifact-" ^ String.make 32 'c' in
      Fs_compat.save_file
        (Filename.concat
           (Filename.concat
              (Common.masc_dir_from_base_path ~base_path:t.base)
              "published_artifacts")
           (corrupt_id ^ ".json"))
        "{corrupt";
      let attachments = Attachment_store.create ~base_path:t.base in
      let put ~retention bytes =
        match
          Attachment_store.put
            ~origin:Attachment_store.User_upload
            ~created_by:"author-a"
            ~retention
            attachments
            ~bytes
        with
        | Ok meta -> meta.Attachment_store.id
        | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)
      in
      let durable = put ~retention:Attachment_store.Durable (gif_marked "durable") in
      let others_frame =
        put
          ~retention:(Attachment_store.Ephemeral { keeper = "kp-someone-else" })
          (gif_marked "others")
      in
      with_unified_router ~t ~sw ~state (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:601).status;
      let admin_csrf = csrf_of t admin in
      let (_ : string) =
        registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":602}|})
      in
      let worker = fresh_browser () in
      Alcotest.(check int) "Worker joins" 200 (sign_in t worker ~user_id:602).status;
      let worker_csrf = csrf_of t worker in
      let made =
        send
          worker
          router
          ~meth:"POST"
          ~path:Masc.Auth_preview_keeper.keepers_path
          ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker_csrf ())
          ~body:{|{"keeper_id":"keeper-1"}|}
      in
      Alcotest.(check int) ("the member makes a Keeper: " ^ made.body) 200 made.status;
      let engine_name =
        match Authz_zone.read t.routes.R.zone with
        | Error (_ : Authz_zone.uncertain) -> Alcotest.fail "the zone is unreadable"
        | Ok trusted ->
          let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
          (match
             Authz_keeper_state.owned_by authz.Authz_state.keepers (user_of t worker)
           with
           | [ (_, (keeper : Authz_keeper_state.keeper)) ] ->
             Engine_name.to_string keeper.engine_name
           | keepers -> Alcotest.failf "%d Keepers of the member" (List.length keepers))
      in
      let own_frame =
        put
          ~retention:(Attachment_store.Ephemeral { keeper = engine_name })
          (gif_marked "own")
      in
      (* The lookup here declares every name. A post to the member's Keeper
         asks the server's own lookup in
         [a_member_keeper_receives_a_direct_post]. *)
      let for_the_member =
        create_post
          ~visibility:Masc.Board.Direct
          ~title:"For the member"
          ("@" ^ User_id.to_string (user_of t worker) ^ " a note for you")
      in
      let get browser path = send browser router ~meth:"GET" ~path in
      let status_of browser path = (get browser path).status in
      let read label path =
        let reply = get worker path in
        Alcotest.(check int) (label ^ ": " ^ reply.body) 200 reply.status;
        reply.body
      in
      let has label sub body =
        Alcotest.(check bool) (label ^ ": " ^ body) true (contains ~sub body)
      in
      let post_path = "/api/v1/board/" ^ post_id ^ "?format=flat" in
      let post = read "a post with its comments" post_path in
      has "the post body" "shared board body" post;
      has "the comment" "first shared comment" post;
      let direct_path = "/api/v1/board/" ^ direct_id ^ "?format=flat" in
      Alcotest.(check int)
        "a Direct post addressed to someone else is not the member's"
        404
        (status_of worker direct_path);
      Alcotest.(check int)
        "nor the Admin's"
        404
        (status_of admin direct_path);
      let own_direct = "/api/v1/board/" ^ for_the_member ^ "?format=flat" in
      has
        "a Direct post addressed to the member"
        "a note for you"
        (read "their Direct post" own_direct);
      Alcotest.(check int) "closed to the Admin" 404 (status_of admin own_direct);
      let spoofed = read "a voter named in the query" (post_path ^ "&voter=author-b") in
      has "is not taken" {|"has_voted":false|} spoofed;
      Alcotest.(check bool)
        "and no vote of theirs is shown"
        false
        (contains ~sub:{|"has_voted":true|} spoofed);
      List.iter
        (fun (label, browser) ->
          let reply = get browser "/api/v1/board/hearths" in
          Alcotest.(check int) (label ^ " reads hearths: " ^ reply.body) 200 reply.status;
          has (label ^ " sees the shared hearth") "kitchen" reply.body;
          Alcotest.(check bool)
            (label ^ " does not see a Direct post's hearth")
            false
            (contains ~sub:"private-hearth" reply.body))
        [ "the member", worker; "the Admin", admin ];
      has "the sub-boards" "announcements" (read "sub-boards" "/api/v1/board/sub-boards");
      has
        "one sub-board"
        "Announcements"
        (read "a sub-board" ("/api/v1/board/sub-boards/" ^ sub_board_id));
      let listing = read "published artifacts" "/api/v1/published-artifacts" in
      has "the artifact" artifact_id listing;
      has "a member is not told why the store failed" "artifact store unavailable" listing;
      Alcotest.(check bool) "nor which file" false (contains ~sub:corrupt_id listing);
      let told = get admin "/api/v1/published-artifacts" in
      Alcotest.(check int) ("the Admin lists them: " ^ told.body) 200 told.status;
      has "the Admin is told which one failed" corrupt_id told.body;
      Alcotest.(check bool)
        "and why"
        false
        (contains ~sub:"artifact store unavailable" told.body);
      has
        "the artifact source"
        "# Shared doc body"
        (read "one artifact" ("/api/v1/published-artifacts/" ^ artifact_id));
      let corrupt = get worker ("/api/v1/published-artifacts/" ^ corrupt_id) in
      Alcotest.(check int) ("an unreadable artifact: " ^ corrupt.body) 503 corrupt.status;
      has "with no host detail" "artifact store unavailable" corrupt.body;
      let diagnosed = get admin ("/api/v1/published-artifacts/" ^ corrupt_id) in
      Alcotest.(check int) "the Admin also receives the storage failure" 503 diagnosed.status;
      let expected =
        match Masc.Published_artifact_store.read ~base_path:t.base ~id:corrupt_id ~revision:None with
        | Error (Masc.Published_artifact_store.Unavailable detail) -> detail
        | Error _ | Ok _ -> Alcotest.fail "expected the retained artifact storage diagnostic"
      in
      Alcotest.(check string) "the authorized Admin receives the store diagnostic"
        expected (Yojson.Safe.from_string diagnosed.body |> Yojson.Safe.Util.member "error"
                  |> Yojson.Safe.Util.to_string);
      let attachment_path id = Attachment_store.url_prefix ^ id in
      Alcotest.(check string)
        "a durable attachment's bytes"
        (gif_marked "durable")
        (read "a durable attachment" (attachment_path durable));
      let (_ : string) = read "its metadata" (attachment_path durable ^ "/meta") in
      let own = get worker (attachment_path own_frame) in
      Alcotest.(check int) ("the member's own Keeper frame: " ^ own.body) 200 own.status;
      Alcotest.(check bool)
        "a browser asks again for another session"
        true
        (List.mem "Cookie" (all "vary" own));
      Alcotest.(check int)
        "another Keeper's frame"
        403
        (status_of worker (attachment_path others_frame));
      List.iter
        (fun path ->
          Alcotest.(check int)
            ("the Admin does not read " ^ path)
            403
            (status_of admin path))
        [ attachment_path own_frame; attachment_path own_frame ^ "/meta" ];
      Alcotest.(check int)
        "an attachment nobody uploaded"
        404
        (status_of worker (attachment_path (Attachment_store.id_prefix ^ String.make 64 '0')));
      let service_token =
        match
          Authz_service_credential.issue
            t.routes.R.zone
            ~service_id:(get_ok (Service_id.of_string "svc-shared-reader"))
            ~draw:(fun () -> "cred-svc-shared-1")
        with
        | Ok token -> Authz_credential_token.Service_credential.to_string token
        | Error error -> Alcotest.fail (Authz_service_credential.error_to_string error)
      in
      List.iter
        (fun path ->
          let bearer token =
            (send
               (fresh_browser ())
               router
               ~meth:"GET"
               ~path
               ~headers:[ "Authorization", "Bearer " ^ token ])
              .status
          in
          Alcotest.(check int)
            ("anonymous GET " ^ path)
            401
            (status_of (fresh_browser ()) path);
          Alcotest.(check int) ("an unknown bearer GET " ^ path) 401 (bearer "not-a-token");
          Alcotest.(check int) ("a service credential GET " ^ path) 403 (bearer service_token))
        [ post_path
        ; "/api/v1/board/hearths"
        ; "/api/v1/board/sub-boards"
        ; "/api/v1/board/sub-boards/" ^ sub_board_id
        ; "/api/v1/published-artifacts"
        ; "/api/v1/published-artifacts/" ^ artifact_id
        ; attachment_path durable
        ; attachment_path own_frame
        ; attachment_path own_frame ^ "/meta"
        ];
      (* On the unified table, write routes require valid CSRF and appropriate role:
         Admin without CSRF gets 403; Worker on Admin-only publish gets 403. *)
      Alcotest.(check int)
        "POST /api/v1/published-artifacts without CSRF is 403"
        403
        (send admin router ~meth:"POST" ~path:"/api/v1/published-artifacts"
           ~headers:(("Content-Type", "application/json") :: changing ()) ~body:{|{}|})
          .status;
      Alcotest.(check int)
        "Worker POST /api/v1/published-artifacts is 403"
        403
        (send worker router ~meth:"POST" ~path:"/api/v1/published-artifacts"
           ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker_csrf ()) ~body:{|{}|})
          .status;
      Alcotest.(check int)
        "POST /api/v1/board/sub-boards without CSRF is 403"
        403
        (send worker router ~meth:"POST" ~path:"/api/v1/board/sub-boards"
           ~headers:(("Content-Type", "application/json") :: changing ()) ~body:{|{}|})
          .status)))
;;

(* A Direct post names a member's Keeper, and the member reads it (issue
   #55858). The Board asks the server's own lookup: the engine does not run a
   person's Keeper, so the lookup finds its engine name in the authorization
   log. The engine name is also a Board author. *)
let a_member_keeper_receives_a_direct_post () =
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
    Fun.protect ~finally:Masc.Board.reset_global_for_test
    @@ fun () ->
    Fun.protect ~finally:Masc.Board_dispatch.reset_for_test
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:None);
      Masc.Board.reset_global_for_test ();
      Masc.Board_dispatch.reset_for_test ();
      Result.get_ok
        (Masc.Board_dispatch.init_jsonl
           ~base_path:(Env_config_core.base_path ())
           ~recipient_lookup:(Masc.Keeper_board_recipient_lookup.make ~config)
           ());
      let create_post ~author ~visibility ~title content =
        Masc.Board_dispatch.create_post
          ~author
          ~title
          ~content
          ~visibility
          ~post_kind:Masc.Board.Human_post
          ()
        |> Result.map (fun (post : Masc.Board.post) -> Masc.Board.Post_id.to_string post.id)
      in
      let posted label = function
        | Ok post_id -> post_id
        | Error failure ->
          Alcotest.failf "%s: %s" label (Masc.Board.Post_publication_failure.to_string failure)
      in
      with_unified_router ~t ~sw ~state (fun router ->
        let admin = fresh_browser () in
        Alcotest.(check int)
          "Admin signs in"
          200
          (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:621).status;
        let admin_csrf = csrf_of t admin in
        let (_ : string) =
          registration_of
            (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":622}|})
        in
        let worker = fresh_browser () in
        Alcotest.(check int) "Worker joins" 200 (sign_in t worker ~user_id:622).status;
        let made =
          send
            worker
            router
            ~meth:"POST"
            ~path:Masc.Auth_preview_keeper.keepers_path
            ~headers:
              (("Content-Type", "application/json") :: changing ~csrf:(csrf_of t worker) ())
            ~body:{|{"keeper_id":"keeper-1"}|}
        in
        Alcotest.(check int) ("the member makes a Keeper: " ^ made.body) 200 made.status;
        let engine_name =
          match Authz_zone.read t.routes.R.zone with
          | Error (_ : Authz_zone.uncertain) -> Alcotest.fail "the zone is unreadable"
          | Ok trusted ->
            let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
            (match Authz_keeper_state.owned_by authz.Authz_state.keepers (user_of t worker) with
             | [ (_, (keeper : Authz_keeper_state.keeper)) ] ->
               Engine_name.to_string keeper.engine_name
             | keepers -> Alcotest.failf "%d Keepers of the member" (List.length keepers))
        in
        let for_the_keeper =
          posted
            "a Direct post to the member's Keeper"
            (create_post
               ~author:"author-a"
               ~visibility:Masc.Board.Direct
               ~title:"For the member's Keeper"
               ("@" ^ engine_name ^ " a note for your Keeper"))
        in
        let by_the_keeper =
          posted
            "a post the Keeper writes"
            (create_post
               ~author:engine_name
               ~visibility:Masc.Board.Public
               ~title:"From the member's Keeper"
               "a note from your Keeper")
        in
        Alcotest.(check bool)
          "a Keeper name the log does not hold is no recipient"
          true
          (Result.is_error
             (create_post
                ~author:"author-a"
                ~visibility:Masc.Board.Direct
                ~title:"For nobody"
                ("@kp-" ^ String.make 32 '0' ^ " a note for nobody")));
        let get browser post_id =
          send browser router ~meth:"GET" ~path:("/api/v1/board/" ^ post_id ^ "?format=flat")
        in
        let to_the_keeper = get worker for_the_keeper in
        Alcotest.(check int)
          ("the member reads the post to their Keeper: " ^ to_the_keeper.body)
          200
          to_the_keeper.status;
        Alcotest.(check bool)
          "with its body"
          true
          (contains ~sub:"a note for your Keeper" to_the_keeper.body);
        Alcotest.(check int) "the Admin does not" 404 (get admin for_the_keeper).status;
        let from_the_keeper = get worker by_the_keeper in
        Alcotest.(check int)
          ("the member reads what the Keeper wrote: " ^ from_the_keeper.body)
          200
          from_the_keeper.status)))
;;

let preview_return_to_and_http_diagnostic () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let browser = fresh_browser () in
    let dashboard_home = send browser router ~meth:"GET" ~path:"/?return_to=%2Fdashboard" in
    Alcotest.(check int) "GET /?return_to=/dashboard" 200 dashboard_home.status;
    Alcotest.(check (list string))
      "honors safe relative return_to=/dashboard"
      [ "/dashboard" ]
      (return_to_of dashboard_home.body);
    Alcotest.(check bool)
      "loopback HTTP authority surfaces explicit cookie transport note"
      true
      (contains ~sub:{|data-cookie-transport="loopback_http_cookies"|} dashboard_home.body);
    let dashboard_account =
      send browser router ~meth:"GET" ~path:"/?return_to=%2Fdashboard%23account"
    in
    Alcotest.(check (list string))
      "maps /dashboard#account to console path that passes Local_path and redirects to /dashboard#account"
      [ Account_page.console_path ]
      (return_to_of dashboard_account.body);
    List.iter
      (fun bad ->
        let reply =
          send
            browser
            router
            ~meth:"GET"
            ~path:("/?return_to=" ^ Uri.pct_encode ~component:`Query_value bad)
        in
        Alcotest.(check (list string))
          ("rejects unsafe return_to " ^ bad)
          [ Account_page.console_path ]
          (return_to_of reply.body))
      [ "//evil.example"
      ; "https://evil.example/pwn"
      ; "/\\evil.example"
      ; "javascript:alert(1)"
      ; "dashboard"
      ; "/<script>"
      ];
    Alcotest.(check string)
      "resolve_return_to accepts safe relative path with query"
      "/dashboard/keepers?tab=active"
      (Masc.Auth_preview.resolve_return_to (Some "/dashboard/keepers?tab=active"));
    let projected_of ~bind_host ~explicit_base_url =
      match
        Server_request_authority.make_trust_policy
          ~bind_host
          ~bind_port:8935
          ~https_port:None
          ~explicit_base_url
      with
      | Ok policy -> Server_request_authority.projection_context policy
      | Error error -> Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
    in
    let remote_http =
      exchange_with_authority
        ~authority:
          (projected_of ~bind_host:"127.0.0.1" ~explicit_base_url:(Some "http://masc.example"))
        router
        ~meth:"GET"
        ~path:"/"
        ~headers:[]
        ~body:""
    in
    Alcotest.(check bool)
      "loopback bind behind plain-HTTP public host renders non_https_cookies_dropped alert"
      true
      (contains ~sub:{|data-cookie-transport="non_https_cookies_dropped"|} remote_http.body
       && contains ~sub:{|role="alert"|} remote_http.body);
    let wildcard_local =
      exchange_with_authority
        ~authority:(projected_of ~bind_host:"0.0.0.0" ~explicit_base_url:None)
        router
        ~meth:"GET"
        ~path:"/"
        ~headers:[]
        ~body:""
    in
    Alcotest.(check bool)
      "wildcard bind serving loopback 127.0.0.1 renders loopback_http_cookies note"
      true
      (contains ~sub:{|data-cookie-transport="loopback_http_cookies"|} wildcard_local.body
       && contains ~sub:{|role="note"|} wildcard_local.body))
;;

let cookie_diagnostic_uses_browser_origin () =
  let check_origin label ~bind_host ~base_url expected =
    let policy =
      match
        Server_request_authority.make_trust_policy
          ~bind_host ~bind_port:8935 ~https_port:None ~explicit_base_url:base_url
      with
      | Ok policy -> policy
      | Error error -> Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
    in
    let status =
      Server_request_authority.projection_context policy
      |> Server_login_http.cookie_transport_of_authority
      |> Authz_browser_request.cookie_transport_code
    in
    Alcotest.(check string) label expected status
  in
  check_origin "local browser can use an HTTP loopback origin on a wildcard bind"
    ~bind_host:"0.0.0.0" ~base_url:None "loopback_http_cookies";
  check_origin "remote HTTP origin remains remote behind a loopback bind"
    ~bind_host:"127.0.0.1" ~base_url:(Some "http://masc.example") "non_https_cookies_dropped";
  check_origin "public HTTPS origin can use Secure cookies behind a loopback bind"
    ~bind_host:"127.0.0.1" ~base_url:(Some "https://masc.example") "https_secure_cookies"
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

(* Unified L3 RBAC matrix covering D1, D2, D3, D4, and #55931 Keeper subpath privacy:
   - D1: GET /auth/session answers 200; /api/v1/shared/* is 404.
   - D2: Admin issues/lists/revokes Player credentials (mplay_...) via /api/v1/play/invites;
         Player is strictly denied 403 on workspace/whoami/POST /mcp/POST /mcp/operator/
         GET /health?full=1 and admitted on POST /mcp/play.
   - D3: Unified POST /mcp on live engine merges masc_my_*/masc_whoami into Human Worker
         tools/list and dispatches masc_whoami via Server_person_mcp; Admin PAT is denied
         403 on POST /mcp/operator while Admin session is admitted.
   - D4: GET /health?full=1 requires Admin session (401 anon, 403 Worker/PAT/Player);
         invalid bearer on GET /health yields 401 (no anonymous fallback);
         host-affecting routes (connector/bind, lane-addons/attach, sub-boards DELETE,
         msx/load, logs/stream, setup/host-accounts/login) deny Worker and Admin PAT with 403;
         #55931 Person Keeper private reads/writes deny Admin (403) and admit Owner, while
         sandbox telemetry admits both Admin and Owner and denies unrelated Worker (403). *)
let unified_rbac_d1_d2_d3_d4_matrix () =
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
        with_unified_router ~t ~sw ~state (fun router ->
          (* Sign in Admin, Worker1, and Worker2. *)
          let admin = fresh_browser () in
          Alcotest.(check int)
            "Admin signs in"
            200
            (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:801).status;
          let admin_csrf = csrf_of t admin in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":802}|})
          in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":803}|})
          in
          let worker1 = fresh_browser () in
          Alcotest.(check int) "Worker1 joins" 200 (sign_in t worker1 ~user_id:802).status;
          let worker1_csrf = csrf_of t worker1 in
          let worker2 = fresh_browser () in
          Alcotest.(check int) "Worker2 joins" 200 (sign_in t worker2 ~user_id:803).status;
          let worker2_csrf = csrf_of t worker2 in
          (* Issue an Admin PAT (Read_state + Use_tool) — MUST NEVER hold CanAdmin. *)
          let admin_pat_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/pats"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:
                {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state","use_tool"]},"expires_at_ms":null}|}
          in
          Alcotest.(check int) ("issue Admin PAT: " ^ admin_pat_reply.body) 200 admin_pat_reply.status;
          let admin_pat =
            match member "token" admin_pat_reply with
            | Some (`String tok) -> tok
            | _ -> Alcotest.failf "no Admin PAT token in %S" admin_pat_reply.body
          in
          let admin_pat_headers = [ "Authorization", "Bearer " ^ admin_pat ] in
          (* D1: GET /auth/session answers 200; /api/v1/shared/* is 404. *)
          let sess_reply = send worker1 router ~meth:"GET" ~path:"/auth/session" in
          Alcotest.(check int) "GET /auth/session" 200 sess_reply.status;
          Alcotest.(check int)
            "deleted /api/v1/shared/board/posts returns 404"
            404
            (send admin router ~meth:"GET" ~path:"/api/v1/shared/board/posts").status;
          (* D2: Admin issues a Player credential (mplay_...) via POST /api/v1/play/invites. *)
          Alcotest.(check int)
            "Worker cannot issue play invites"
            403
            (send
               worker1
               router
               ~meth:"POST"
               ~path:"/api/v1/play/invites"
               ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker1_csrf ())
               ~body:{|{"player_name":"arcadeguest"}|})
              .status;
          let invite_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/play/invites"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:{|{"name":"arcadeguest","hours":1}|}
          in
          Alcotest.(check int) ("Admin issues play invite: " ^ invite_reply.body) 201 invite_reply.status;
          let player_token =
            match member "link" invite_reply with
            | Some (`String link) ->
              (match String.index_opt link '#' with
               | Some idx -> String.sub link (idx + 1) (String.length link - idx - 1)
               | None -> Alcotest.failf "no #token fragment in invite link %S" link)
            | _ -> Alcotest.failf "no player invite link in %S" invite_reply.body
          in
          Alcotest.(check bool)
            "player token uses mplay_ prefix"
            true
            (String.starts_with ~prefix:"mplay_" player_token);
          let invites_list = send admin router ~meth:"GET" ~path:"/api/v1/play/invites" in
          Alcotest.(check int) "Admin lists play invites" 200 invites_list.status;
          Alcotest.(check bool)
            "play invites list includes arcadeguest"
            true
            (contains ~sub:"\"arcadeguest\"" invites_list.body);
          let player_headers = [ "Authorization", "Bearer " ^ player_token ] in
          (* Player is strictly denied all workspace/admin/whoami/MCP-full endpoints (403). *)
          List.iter
            (fun (meth, path) ->
              let reply = send (fresh_browser ()) router ~meth ~path ~headers:player_headers in
              Alcotest.(check int)
                (Printf.sprintf "Player %s %s denied 403 (%s)" meth path reply.body)
                403
                reply.status)
            [ "GET", "/api/v1/auth/whoami"
            ; "GET", "/api/v1/dashboard/shell"
            ; "GET", "/health"
            ; "GET", "/health?full=1"
            ; "POST", "/mcp"
            ; "POST", "/mcp/operator"
            ];
          (* Player IS admitted on POST /mcp/play (Seat profile). *)
          let mcp_accept =
            [ "Content-Type", "application/json"
            ; "Accept", "application/json, text/event-stream"
            ]
          in
          let init_body ~id client_name =
            rpc
              ~id
              "initialize"
              ~params:
                (`Assoc
                   [ "protocolVersion", `String "2025-06-18"
                   ; "capabilities", `Assoc []
                   ; "clientInfo", `Assoc [ "name", `String client_name; "version", `String "1" ]
                   ])
          in
          let play_init =
            send_async
              ~clock
              (fresh_browser ())
              router
              ~meth:"POST"
              ~path:"/mcp/play"
              ~headers:(mcp_accept @ player_headers)
              ~body:(init_body ~id:10 "player")
              ()
          in
          Alcotest.(check int) ("Player POST /mcp/play initialize: " ^ play_init.body) 200 play_init.status;
          (* Revoking the play invite immediately rejects the Player token with 401. *)
          let revoke_reply =
            send
              admin
              router
              ~meth:"DELETE"
              ~path:"/api/v1/play/invites/arcadeguest"
              ~headers:(changing ~csrf:admin_csrf ())
          in
          Alcotest.(check int) ("Admin revokes play invite: " ^ revoke_reply.body) 200 revoke_reply.status;
          Alcotest.(check int)
            "Revoked Player token denied 401 on POST /mcp/play"
            401
            (send
               (fresh_browser ())
               router
               ~meth:"POST"
               ~path:"/mcp/play"
               ~headers:(mcp_accept @ player_headers)
               ~body:(init_body ~id:10 "player"))
              .status;
          (* D3: Unified POST /mcp merges masc_whoami & masc_my_* into Human Worker tools/list
             and executes masc_whoami through Server_person_mcp. *)
          let worker_mcp_headers =
            mcp_accept @ changing ~csrf:worker1_csrf ()
          in
          let worker_init =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_headers
              ~body:(init_body ~id:11 "worker1")
              ()
          in
          Alcotest.(check int) ("Worker unified POST /mcp initialize: " ^ worker_init.body) 200 worker_init.status;
          let worker_mcp_session_headers =
            match all "mcp-session-id" worker_init with
            | [ sid ] -> ("Mcp-Session-Id", sid) :: worker_mcp_headers
            | [] | _ :: _ :: _ -> worker_mcp_headers
          in
          let worker_list =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_session_headers
              ~body:(rpc ~id:12 "tools/list")
              ()
          in
          Alcotest.(check int) ("Worker unified POST /mcp tools/list: " ^ worker_list.body) 200 worker_list.status;
          Alcotest.(check bool)
            "unified tools/list includes masc_whoami"
            true
            (contains ~sub:"\"masc_whoami\"" worker_list.body);
          Alcotest.(check bool)
            "unified tools/list includes masc_my_keepers"
            true
            (contains ~sub:"\"masc_my_keepers\"" worker_list.body);
          let worker_whoami =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_session_headers
              ~body:(rpc ~id:13 "tools/call" ~params:(`Assoc [ "name", `String "masc_whoami"; "arguments", `Assoc [] ]))
              ()
          in
          Alcotest.(check int) ("Worker unified POST /mcp masc_whoami: " ^ worker_whoami.body) 200 worker_whoami.status;
          Alcotest.(check bool)
            "unified masc_whoami returns Worker principal"
            true
            (contains ~sub:(User_id.to_string (user_of t worker1)) worker_whoami.body);
          (* Cross-principal POST/DELETE on worker1's Mcp-Session-Id are denied 403
             without leaking the victim session id in headers or Set-Cookie. *)
          let worker1_sid =
            match all "mcp-session-id" worker_init with
            | [ sid ] -> sid
            | [] | _ :: _ :: _ -> Alcotest.fail "expected worker1 mcp-session-id"
          in
          let worker2_spoof_headers =
            mcp_accept @ changing ~csrf:worker2_csrf () @ [ "Mcp-Session-Id", worker1_sid ]
          in
          let spoof_post =
            send
              worker2
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker2_spoof_headers
              ~body:(rpc ~id:99 "tools/list")
          in
          Alcotest.(check int)
            ("Worker2 POST /mcp with Worker1 session denied 403: " ^ spoof_post.body)
            403
            spoof_post.status;
          Alcotest.(check bool)
            "spoof POST 403 does not echo victim Mcp-Session-Id header"
            true
            (all "mcp-session-id" spoof_post = []);
          Alcotest.(check bool)
            "spoof POST 403 does not set victim mcp-session-id cookie"
            false
            (List.exists
               (fun cookie -> contains ~sub:"mcp-session-id=" cookie)
               (all "set-cookie" spoof_post));
          let spoof_delete =
            send
              worker2
              router
              ~meth:"DELETE"
              ~path:"/mcp"
              ~headers:worker2_spoof_headers
          in
          Alcotest.(check int)
            ("Worker2 DELETE /mcp with Worker1 session denied 403: " ^ spoof_delete.body)
            403
            spoof_delete.status;
          Alcotest.(check bool)
            "spoof DELETE 403 does not echo victim Mcp-Session-Id header"
            true
            (all "mcp-session-id" spoof_delete = []);
          Alcotest.(check bool)
            "spoof DELETE 403 does not set victim mcp-session-id cookie"
            false
            (List.exists
               (fun cookie -> contains ~sub:"mcp-session-id=" cookie)
               (all "set-cookie" spoof_delete));
          let worker1_after_spoof =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_session_headers
              ~body:(rpc ~id:100 "tools/list")
              ()
          in
          Alcotest.(check int)
            ("Worker1 session survives spoof attempts: " ^ worker1_after_spoof.body)
            200
            worker1_after_spoof.status;
          (* Admin PAT is DENIED 403 on POST /mcp/operator; Admin Session is ADMITTED. *)
          Alcotest.(check int)
            "Admin PAT denied 403 on POST /mcp/operator"
            403
            (send
               (fresh_browser ())
               router
               ~meth:"POST"
               ~path:"/mcp/operator"
               ~headers:(mcp_accept @ admin_pat_headers)
               ~body:(init_body ~id:14 "pat"))
              .status;
          let admin_op_mcp =
            send_async
              ~clock
              admin
              router
              ~meth:"POST"
              ~path:"/mcp/operator"
              ~headers:(mcp_accept @ changing ~csrf:admin_csrf ())
              ~body:(init_body ~id:15 "admin")
              ()
          in
          Alcotest.(check int) ("Admin session POST /mcp/operator: " ^ admin_op_mcp.body) 200 admin_op_mcp.status;
          (* D4: GET /health & GET /health?full=1 RBAC. *)
          let anon_health = send (fresh_browser ()) router ~meth:"GET" ~path:"/health" in
          Alcotest.(check int) "anonymous GET /health is 200" 200 anon_health.status;
          Alcotest.(check bool)
            "anonymous GET /health carries Multi_account"
            true
            (contains ~sub:"\"Multi_account\"" anon_health.body);
          Alcotest.(check int)
            "invalid bearer on GET /health is 401 (no anonymous fallback)"
            401
            (send
               (fresh_browser ())
               router
               ~meth:"GET"
               ~path:"/health"
               ~headers:[ "Authorization", "Bearer invalid-token-value" ])
              .status;
          Alcotest.(check int)
            "anonymous GET /health?full=1 is 401"
            401
            (send (fresh_browser ()) router ~meth:"GET" ~path:"/health?full=1").status;
          Alcotest.(check int)
            "Worker GET /health?full=1 is 403"
            403
            (send worker1 router ~meth:"GET" ~path:"/health?full=1").status;
          Alcotest.(check int)
            "Admin PAT GET /health?full=1 is 403"
            403
            (send (fresh_browser ()) router ~meth:"GET" ~path:"/health?full=1" ~headers:admin_pat_headers)
              .status;
          let full_health = send admin router ~meth:"GET" ~path:"/health?full=1" in
          Alcotest.(check int) ("Admin session GET /health?full=1: " ^ full_health.body) 200 full_health.status;
          Alcotest.(check bool)
            "Admin GET /health?full=1 preserves account_mode Multi_account"
            true
            (contains ~sub:"\"Multi_account\"" full_health.body);
          (* D4: Host-affecting route elevations deny Worker and Admin PAT with 403. *)
          List.iter
            (fun (meth, path) ->
              let w_reply =
                send worker1 router ~meth ~path
                  ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker1_csrf ())
                  ~body:{|{}|}
              in
              Alcotest.(check int)
                (Printf.sprintf "Worker denied 403 on elevated %s %s (%s)" meth path w_reply.body)
                403
                w_reply.status;
              let pat_reply =
                send (fresh_browser ()) router ~meth ~path
                  ~headers:(("Content-Type", "application/json") :: admin_pat_headers)
                  ~body:{|{}|}
              in
              Alcotest.(check int)
                (Printf.sprintf "Admin PAT denied 403 on elevated %s %s (%s)" meth path pat_reply.body)
                403
                pat_reply.status)
            [ "POST", "/api/v1/gate/connector/bind"
            ; "POST", "/api/v1/lane-addons/attach"
            ; "DELETE", "/api/v1/board/sub-boards/sb-1"
            ; "POST", "/api/v1/msx/load"
            ; "GET", "/api/v1/dashboard/logs/stream"
            ; "POST", "/api/v1/setup/host-accounts/login"
            ];
          (* #55931 / D4: Person Keeper subpath privacy (Owner-only private reads/writes;
             Admin OR Owner for sandbox telemetry). *)
          let made =
            send
              worker1
              router
              ~meth:"POST"
              ~path:Masc.Auth_preview_keeper.keepers_path
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker1_csrf ())
              ~body:{|{"keeper_id":"priv-keeper"}|}
          in
          Alcotest.(check int) ("Worker1 creates Person Keeper: " ^ made.body) 200 made.status;
          let person_keeper =
            match Authz_zone.read t.routes.R.zone with
            | Error _ -> Alcotest.fail "zone unreadable"
            | Ok trusted ->
              let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
              (match Authz_keeper_state.owned_by authz.Authz_state.keepers (user_of t worker1) with
               | [ (_, keeper) ] -> Engine_name.to_string keeper.engine_name
               | ks -> Alcotest.failf "expected 1 keeper, got %d" (List.length ks))
          in
          Alcotest.(check int)
            "Admin DENIED 403 on Person Keeper private memory-journal"
            403
            (send admin router ~meth:"GET" ~path:("/api/v1/keepers/" ^ person_keeper ^ "/memory-journal"))
              .status;
          Alcotest.(check int)
            "Worker2 DENIED 403 on Worker1 Person Keeper memory-journal"
            403
            (send worker2 router ~meth:"GET" ~path:("/api/v1/keepers/" ^ person_keeper ^ "/memory-journal"))
              .status;
          let chat_body =
            Yojson.Safe.to_string
              (`Assoc
                 [ "name", `String person_keeper
                 ; "message", `String "hi"
                 ; "request_id", `String "req-admin-denied-1"
                 ])
          in
          Alcotest.(check int)
            "Admin DENIED 403 on Person Keeper private chat/stream (async body context preserved)"
            403
            (send
               admin
               router
               ~meth:"POST"
               ~path:"/api/v1/keepers/chat/stream"
               ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
               ~body:chat_body)
              .status;
          Alcotest.(check bool)
            "Owner passes RBAC on own Person Keeper memory-journal (not 401/403)"
            true
            (let status =
               (send worker1 router ~meth:"GET" ~path:("/api/v1/keepers/" ^ person_keeper ^ "/memory-journal"))
                 .status
             in
             status <> 401 && status <> 403);
          Alcotest.(check bool)
            "Admin passes RBAC on Person Keeper sandbox telemetry (not 401/403)"
            true
            (let status =
               (send admin router ~meth:"GET" ~path:("/api/v1/infra/sandboxes/" ^ person_keeper)).status
             in
             status <> 401 && status <> 403);
          Alcotest.(check int)
            "Worker2 DENIED 403 on Worker1 Person Keeper sandbox telemetry"
            403
            (send worker2 router ~meth:"GET" ~path:("/api/v1/infra/sandboxes/" ^ person_keeper)).status))))
;;

(* End-to-end startup -> ready handoff for unified POST /mcp (#61175):
   - Stateful initialize while not engine_ready issues and binds Mcp-Session-Id.
   - Owner continues using it before and after engine_ready without re-initializing.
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
    Fun.protect ~finally:Masc.Board.reset_global_for_test
    @@ fun () ->
    Fun.protect ~finally:Masc.Board_dispatch.reset_for_test
    @@ fun () ->
    Masc.Board.reset_global_for_test ();
    Masc.Board_dispatch.reset_for_test ();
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
              let startup_list =
                mcp
                  ~headers:worker1_session_headers
                  (fresh_browser ())
                  router
                  (rpc ~id:2 "tools/list")
              in
              Alcotest.(check int)
                ("startup owner tools/list: " ^ startup_list.body)
                200
                startup_list.status;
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
              Server_auth.publish_server_state state;
              Masc.Server_startup_state.For_testing.restore
                { (Masc.Server_startup_state.snapshot ()) with
                  state_ready = true
                ; phase = Masc.Server_startup_state.Ready
                };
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

(* Regression for Play SSE (/api/v1/play/events) binding re-validation and expiry:
   Session, PAT, Service_credential, and Player_credential bindings must all
   be re-validated against the live authorization zone (closing the stream on
   revocation, principal disable, or missing Use_tool PAT scope) and must
   report accurate expiry deadlines for Session, bounded PAT, and Player_credential. *)
let play_events_sse_binding_revocation_and_expiry () =
  let module Play_events = Server_routes_http_routes_play_events.For_testing in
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
    Fun.protect ~finally:Masc.Board.reset_global_for_test
    @@ fun () ->
    Fun.protect ~finally:Masc.Board_dispatch.reset_for_test
    @@ fun () ->
    Masc.Board.reset_global_for_test ();
    Masc.Board_dispatch.reset_for_test ();
    Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock t.env in
      let mono_clock = Eio.Stdenv.mono_clock t.env in
      let net = Eio.Stdenv.net t.env in
      Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
        let state =
          Masc.Mcp_server_eio.create_state_eio
            ~sw
            ~proc_mgr:(Eio.Stdenv.process_mgr t.env)
            ~fs:(Eio.Stdenv.fs t.env)
            ~clock
            ~mono_clock
            ~net
            ~base_path:t.base
        in
      ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
      with_unified_router ~t ~sw ~state (fun router ->
        let admin = fresh_browser () in
        Alcotest.(check int)
          "Admin signs in"
          200
          (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:851).status;
        let admin_csrf = csrf_of t admin in
        let (_ : string) =
          registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":852}|})
        in
        let worker1 = fresh_browser () in
        Alcotest.(check int) "Worker1 joins" 200 (sign_in t worker1 ~user_id:852).status;
        let worker1_csrf = csrf_of t worker1 in
        let worker1_uid = user_of t worker1 in
        let admin_uid = user_of t admin in
        let pat_expiry_ms = start_ms + 3_600_000 in
        let issue_pat browser csrf ~effects ~expires_at_ms =
          let body =
            Yojson.Safe.to_string
              (`Assoc
                 [ ( "scope"
                   , `Assoc
                       [ "runtimes", `String "all"
                       ; "channels", `List [ `String "direct" ]
                       ; "allowed_effects", `List (List.map (fun e -> `String e) effects)
                       ] )
                 ; ( "expires_at_ms"
                   , match expires_at_ms with
                     | None -> `Null
                     | Some ms -> `Int ms )
                 ])
          in
          let reply =
            send
              browser
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/pats"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
              ~body
          in
          Alcotest.(check int) ("issue PAT: " ^ reply.body) 200 reply.status;
          match member "pat_id" reply, member "token" reply with
          | Some (`String pid), Some (`String tok) -> get_ok (Pat_id.of_string pid), tok
          | _ -> Alcotest.failf "missing pat_id/token in %S" reply.body
        in
        let admin_pat_id, _admin_pat_tok =
          issue_pat admin admin_csrf ~effects:[ "read_state"; "use_tool" ] ~expires_at_ms:(Some pat_expiry_ms)
        in
        let ro_pat_id, _ro_pat_tok =
          issue_pat admin admin_csrf ~effects:[ "read_state" ] ~expires_at_ms:None
        in
        let worker_pat_id, _worker_pat_tok =
          issue_pat worker1 worker1_csrf ~effects:[ "read_state"; "use_tool" ] ~expires_at_ms:None
        in
        let svc_id = get_ok (Service_id.of_string "svc-play-sse") in
        let svc_cred_id =
          match
            Authz_service_credential.issue
              t.routes.R.zone
              ~service_id:svc_id
              ~draw:(fun () -> "cred-play-sse-1")
          with
          | Ok token -> Authz_credential_token.Service_credential.id token
          | Error err -> Alcotest.fail (Authz_service_credential.error_to_string err)
        in
        let invite_reply =
          send
            admin
            router
            ~meth:"POST"
            ~path:"/api/v1/play/invites"
            ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
            ~body:{|{"name":"sseguest","hours":1}|}
        in
        Alcotest.(check int) ("Admin issues play invite: " ^ invite_reply.body) 201 invite_reply.status;
        let trusted_snap =
          match Authz_zone.read t.routes.R.zone with
          | Error _ -> Alcotest.fail "zone unreadable"
          | Ok trusted -> trusted
        in
        let authz_state = (trusted_snap :> Authz_zone.snapshot).Authz_zone.state in
        let session_caller_of_browser browser =
          match List.assoc_opt Q.session_cookie browser.cookies with
          | None -> Alcotest.fail "browser has no session cookie"
          | Some raw ->
            let req =
              { Masc.Auth_gate.credentials =
                  { Authz_credential_presentation.authorization = []
                  ; internal_token = []
                  ; session_cookies = [ raw ]
                  ; query_credential = false
                  }
              ; method_ = Q.Safe
              ; origin = Q.No_origin
              ; csrf = None
              }
            in
            (match
               Server_account_dashboard_bridge.authorize
                 trusted_snap
                 ~now_ms:start_ms
                 Server_account_dashboard_bridge.Workspace_read
                 req
             with
             | Error answer -> Alcotest.failf "session authorize failed: %s" answer.R.body
             | Ok auth -> auth.Server_account_dashboard_bridge.caller)
        in
        let admin_sess_caller = session_caller_of_browser admin in
        let worker_sess_caller = session_caller_of_browser worker1 in
        let admin_sid =
          match admin_sess_caller.Masc.Auth_gate.binding with
          | Masc.Auth_gate.Session sid -> sid
          | Masc.Auth_gate.Pat _ | Masc.Auth_gate.Service_credential _ | Masc.Auth_gate.Player_credential _ ->
            Alcotest.fail "expected Session binding for admin"
        in
        let worker_sid =
          match worker_sess_caller.Masc.Auth_gate.binding with
          | Masc.Auth_gate.Session sid -> sid
          | Masc.Auth_gate.Pat _ | Masc.Auth_gate.Service_credential _ | Masc.Auth_gate.Player_credential _ ->
            Alcotest.fail "expected Session binding for worker1"
        in
        let player_cred_id =
          match Authz_player_credential_state.bindings authz_state.Authz_state.player_credentials with
          | (cid, _) :: _ -> cid
          | [] -> Alcotest.fail "no player credential in authz state"
        in
        let make_caller ~principal ~role ~pat_binding binding : Masc.Auth_gate.authenticated =
          { Masc.Auth_gate.principal; role; pat_binding; binding; narrowing = Auth.Unnarrowed }
        in
        let admin_pat_caller =
          make_caller
            ~principal:(Principal.Human admin_uid)
            ~role:Masc_domain.Admin
            ~pat_binding:Pat_binding.Not_pat
            (Masc.Auth_gate.Pat admin_pat_id)
        in
        let svc_caller =
          make_caller
            ~principal:(Principal.Service svc_id)
            ~role:Masc_domain.Worker
            ~pat_binding:Pat_binding.Not_pat
            (Masc.Auth_gate.Service_credential svc_cred_id)
        in
        let player_caller =
          make_caller
            ~principal:(Principal.Human admin_uid)
            ~role:Masc_domain.Player
            ~pat_binding:Pat_binding.Not_pat
            (Masc.Auth_gate.Player_credential player_cred_id)
        in
        (* Verify real expiry deadlines for Session, bounded PAT, Service_credential, and Player_credential. *)
        let expected_session_exp =
          match Authz_session_state.find authz_state.Authz_state.sessions admin_sid with
          | Some s ->
            Some
              (float_of_int (s.Authz_session_state.issued_at_ms + Authz_session_state.lifetime_ms)
               /. 1000.0)
          | None -> Alcotest.fail "admin session not found in authz state"
        in
        Alcotest.(check (option (float 0.001)))
          "Session reports real issued_at + lifetime expiry"
          expected_session_exp
          (Play_events.expires_at_of_multi_account ~authz_state admin_sess_caller);
        Alcotest.(check (option (float 0.001)))
          "Bounded PAT reports real expires_at_ms expiry"
          (Some (float_of_int pat_expiry_ms /. 1000.0))
          (Play_events.expires_at_of_multi_account ~authz_state admin_pat_caller);
        Alcotest.(check (option (float 0.001)))
          "Service_credential has no fixed expiry (revocation-only)"
          None
          (Play_events.expires_at_of_multi_account ~authz_state svc_caller);
        Alcotest.(check bool)
          "Player_credential reports real expiry"
          true
          (Option.is_some (Play_events.expires_at_of_multi_account ~authz_state player_caller));
        (* Active bindings are admitted; read-only PAT lacking Use_tool is refused;
           Admin PAT never holds CanAdmin. *)
        Alcotest.(check bool)
          "active Admin Session admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session admin_sid));
        Alcotest.(check bool)
          "active Worker Session admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session worker_sid));
        Alcotest.(check bool)
          "active Admin PAT with Use_tool admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat admin_pat_id));
        Alcotest.(check bool)
          "active Worker PAT with Use_tool admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat worker_pat_id));
        Alcotest.(check bool)
          "read-only PAT without Use_tool refused"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat ro_pat_id));
        Alcotest.(check bool)
          "Admin PAT never satisfies CanAdmin"
          false
          (Server_auth_context.multi_account_binding_active
             ~permission:Masc_domain.CanAdmin
             (Masc.Auth_gate.Pat admin_pat_id));
        Alcotest.(check bool)
          "active Service_credential admitted"
          true
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Service_credential svc_cred_id));
        Alcotest.(check bool)
          "active Player_credential admitted"
          true
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Player_credential player_cred_id));
        (* Revoking each binding immediately closes the Play SSE guard. *)
        let revoke_play =
          send
            admin
            router
            ~meth:"DELETE"
            ~path:"/api/v1/play/invites/sseguest"
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("revoke play invite: " ^ revoke_play.body) 200 revoke_play.status;
        Alcotest.(check bool)
          "revoked Player_credential closes Play SSE"
          false
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Player_credential player_cred_id));
        (match Authz_service_credential.revoke t.routes.R.zone svc_cred_id with
         | Ok () -> ()
         | Error err -> Alcotest.fail (Authz_service_credential.error_to_string err));
        Alcotest.(check bool)
          "revoked Service_credential closes Play SSE"
          false
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Service_credential svc_cred_id));
        let revoke_pat =
          send
            admin
            router
            ~meth:"DELETE"
            ~path:("/api/v1/auth/pats/" ^ Pat_id.to_string admin_pat_id)
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("revoke PAT: " ^ revoke_pat.body) 204 revoke_pat.status;
        Alcotest.(check bool)
          "revoked PAT closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat admin_pat_id));
        (* Disabling a Human principal immediately invalidates both its Session and its PAT. *)
        let disable_worker =
          send
            admin
            router
            ~meth:"POST"
            ~path:("/api/v1/auth/members/" ^ User_id.to_string worker1_uid ^ "/disable")
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("disable worker1: " ^ disable_worker.body) 200 disable_worker.status;
        Alcotest.(check bool)
          "disabled principal's Session closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session worker_sid));
        Alcotest.(check bool)
          "disabled principal's PAT closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat worker_pat_id));
        (* Signing out revokes the Admin Session. *)
        let logout =
          send
            admin
            router
            ~meth:"POST"
            ~path:"/auth/logout"
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("admin logout: " ^ logout.body) 204 logout.status;
        Alcotest.(check bool)
          "revoked Admin Session closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session admin_sid))))))
;;

let local_operator_setup_resume_config_directory_authorization () =
  (* The process has one Board store, and [create_state_eio] binds it to the
     first BasePath it opens. A second root in the same process is refused
     (#47388). Each check below opens its own root and deletes it on the way
     out, so each one starts and ends with no Board store bound. *)
  let with_unbound_board f =
    Fun.protect ~finally:Masc.Board.reset_global_for_test
    @@ fun () ->
    Fun.protect ~finally:Masc.Board_dispatch.reset_for_test
    @@ fun () ->
    Masc.Board.reset_global_for_test ();
    Masc.Board_dispatch.reset_for_test ();
    f ()
  in
  let check_oauth_admin_refused () =
    with_installation (fun t ->
      with_unbound_board @@ fun () ->
      Eio.Switch.run (fun sw ->
        let clock = Eio.Stdenv.clock t.env in
        let mono_clock = Eio.Stdenv.mono_clock t.env in
        let net = Eio.Stdenv.net t.env in
        Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
          let state =
            Masc.Mcp_server_eio.create_state_eio
              ~sw
              ~proc_mgr:(Eio.Stdenv.process_mgr t.env)
              ~fs:(Eio.Stdenv.fs t.env)
              ~clock
              ~mono_clock
              ~net
              ~base_path:t.base
          in
          ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
          with_unified_router ~t ~sw ~state (fun router ->
            let admin = fresh_browser () in
            Alcotest.(check int)
              "OAuth Admin signs in"
              200
              (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:901).status;
            let admin_csrf = csrf_of t admin in
            let admin_uid = user_of t admin in
            let trusted_snap =
              match Z.read t.routes.R.zone with
              | Ok trusted -> (trusted :> Z.snapshot).Z.state
              | Error err -> Alcotest.fail (Z.uncertain_to_string err)
            in
            let oauth_caller =
              { Masc.Auth_gate.principal = Principal.Human admin_uid
              ; binding = Masc.Auth_gate.Session (get_ok (Session_id.of_string "oauth-admin-sess"))
              ; pat_binding = Pat_binding.Not_pat
              ; role = Masc_domain.Admin
              ; narrowing = Auth.Unnarrowed
              }
            in
            Alcotest.(check bool)
              "GitHub OAuth Admin is not the local operator session"
              false
              (Server_auth_context.is_local_operator_session ~state:trusted_snap oauth_caller);
            let reply =
              send
                admin
                router
                ~meth:"POST"
                ~path:"/api/v1/runtime/setup/resume"
                ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
                ~body:{|{"expected_config_directory":"/tmp/nonexistent-config-dir"}|}
            in
            Alcotest.(check int)
              ("OAuth Admin cannot confirm the configuration directory: " ^ reply.body)
              403
              reply.status;
            Alcotest.(check bool)
              "403 names local Setup operator"
              true
              (contains ~sub:"Only the local Setup operator" reply.body)))))
  in
  let check_local_operator_allowed () =
    Eio_main.run (fun env ->
      let root = Filename.temp_dir "server-login-local-op-" "" in
      let previous = Sys.getenv_opt config_home in
      Fun.protect
        ~finally:(fun () ->
          (match previous with
           | Some value -> Unix.putenv config_home value
           | None -> Unix.unsetenv config_home);
          remove_tree root)
        (fun () ->
          Unix.putenv config_home (Filename.concat root "xdg");
          let base = Filename.concat root "base" in
          Unix.mkdir base 0o700;
          let config = Filename.concat root "config" in
          let now_ms () = start_ms in
          let booted =
            match
              Authz_activation.auto_bootstrap
                ~base_path:base
                ~config_dir:(Some config)
                ~external_store:None
                ~operator_keepers:[]
                ~now_ms
            with
            | Ok booted -> booted
            | Error err -> Alcotest.fail (Authz_activation.auto_bootstrap_error_to_string err)
          in
          let zone =
            match
              Z.open_at_start ~changes:None
                ~now_ms
                ~log_path:(Authz_log.path_of_base_path ~base_path:base)
                ~store_path:booted.Authz_activation.external_store
            with
            | Ok zone -> zone
            | Error err -> Alcotest.fail (Z.open_error_to_string err)
          in
          let local_cookie =
            match Authz_local_operator.read_session ~base_path:base with
            | Ok cookie -> cookie
            | Error err -> Alcotest.fail (Authz_local_operator.session_read_error_to_string err)
          in
          let trusted =
            match Z.read zone with
            | Ok trusted -> trusted
            | Error err -> Alcotest.fail (Z.uncertain_to_string err)
          in
          let authz_state = (trusted :> Z.snapshot).Z.state in
          let local_sid =
            match Authz_browser_session.authenticate trusted ~now_ms:start_ms local_cookie with
            | Ok { Authz_browser_session.session_id; user_id = _; expires_at_ms = _ } -> session_id
            | Error err -> Alcotest.fail (Authz_browser_session.refusal_to_string err)
          in
          let local_session_caller =
            { Masc.Auth_gate.principal = Principal.Human booted.Authz_activation.user_id
            ; binding = Masc.Auth_gate.Session local_sid
            ; pat_binding = Pat_binding.Not_pat
            ; role = Masc_domain.Admin
            ; narrowing = Auth.Unnarrowed
            }
          in
          let local_pat_caller =
            { Masc.Auth_gate.principal = Principal.Human booted.Authz_activation.user_id
            ; binding = Masc.Auth_gate.Pat (get_ok (Pat_id.of_string "local-op-pat-1"))
            ; pat_binding =
                Pat_binding.Pat
                  { Pat_scope.scope = Authz_local_operator.mcp_pat_scope; expires_at = None }
            ; role = Masc_domain.Admin
            ; narrowing = Auth.Unnarrowed
            }
          in
          Alcotest.(check bool)
            "Local_operator Admin browser session satisfies is_local_operator_session"
            true
            (Server_auth_context.is_local_operator_session ~state:authz_state local_session_caller);
          Alcotest.(check bool)
            "Local_operator PAT never satisfies is_local_operator_session"
            false
            (Server_auth_context.is_local_operator_session ~state:authz_state local_pat_caller);
          let pending_intent : Authz_external_store.intent =
            { previous_record_hash = Authz_record.Hash.genesis
            ; intended_next_record_digest =
                (match Authz_record.Hash.of_hex (String.make 64 'b') with
                 | Some h -> h
                 | None -> Alcotest.fail "invalid hex hash")
            ; change =
                Authz_external_store.Change.Authz
                  { event = Authz_external_store.Change.Revoke
                  ; subject =
                      Authz_records.Subject.Principal
                        (Principal.Human booted.Authz_activation.user_id)
                  }
            }
          in
          let pending_state =
            match Authz_state.held_of_intent pending_intent with
            | Some held -> Authz_state.hold_revocations authz_state [ held ]
            | None -> Alcotest.fail "Revoke intent must produce a held revocation"
          in
          Alcotest.(check bool)
            "Local_operator Admin session with pending revocation is refused"
            false
            (Server_auth_context.is_local_operator_session ~state:pending_state local_session_caller);
          let routes =
            { R.zone
            ; transactions = Oidc_login_transaction.create ()
            ; google = None
            ; github = None
            ; get = (fun ~url:_ ~headers:_ -> answer "")
            ; post = (fun ~url:_ ~headers:_ ~body:_ -> answer "")
            ; now = (fun () -> start_instant)
            ; draw
            }
          in
          with_unbound_board @@ fun () ->
          Eio.Switch.run (fun sw ->
            let t =
              { router = Http.Router.create ()
              ; routes
              ; github = { grants = Hashtbl.create 1; tokens = Hashtbl.create 1; issued = ref 0 }
              ; base
              ; env
              ; sw
              }
            in
            let clock = Eio.Stdenv.clock env in
            let mono_clock = Eio.Stdenv.mono_clock env in
            let net = Eio.Stdenv.net env in
            Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
              let state =
                Masc.Mcp_server_eio.create_state_eio
                  ~sw
                  ~proc_mgr:(Eio.Stdenv.process_mgr env)
                  ~fs:(Eio.Stdenv.fs env)
                  ~clock
                  ~mono_clock
                  ~net
                  ~base_path:base
              in
              ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
              with_unified_router ~t ~sw ~state (fun router ->
                let local_browser =
                  { cookies = [ Q.session_cookie, Authz_browser_session.Cookie.to_value local_cookie ] }
                in
                let local_csrf = Authz_browser_session.csrf_token local_cookie in
                let mismatch =
                  send
                    local_browser
                    router
                    ~meth:"POST"
                    ~path:"/api/v1/runtime/setup/resume"
                    ~headers:(("Content-Type", "application/json") :: changing ~csrf:local_csrf ())
                    ~body:{|{"expected_config_directory":"/tmp/nonexistent-config-dir"}|}
                in
                Alcotest.(check int)
                  ("Local_operator session passes auth check and gets 409 on a mismatched configuration directory: "
                   ^ mismatch.body)
                  409
                  mismatch.status;
                Alcotest.(check bool)
                  "409 reports different configuration directory"
                  true
                  (contains ~sub:"a different configuration directory" mismatch.body);
                let pat_reply =
                  send
                    local_browser
                    router
                    ~meth:"POST"
                    ~path:Login_pat_routes.path
                    ~headers:(("Content-Type", "application/json") :: changing ~csrf:local_csrf ())
                    ~body:(Authz_local_operator.mcp_pat_issue_body ~expires_at_ms:None)
                in
                Alcotest.(check int)
                  ("Local_operator session issues MCP PAT via HTTP: " ^ pat_reply.body)
                  200
                  pat_reply.status;
                match member "token" pat_reply with
                | Some (`String raw_tok) ->
                  (match Authz_credential_token.read raw_tok with
                   | Authz_credential_token.Pat_token (_ : Authz_credential_token.Pat.t) -> ()
                   | _ -> Alcotest.failf "expected mpat_ token, got %S" raw_tok)
                | _ -> Alcotest.failf "PAT response omitted token: %s" pat_reply.body)))))
  in
  check_oauth_admin_refused ();
  check_local_operator_allowed ()
;;

(* RFC keeper-events-reach-their-readers §8, HTTP. Admin, a Member who owns a
   Person Keeper, and another Member each open the hub's observer streams
   (/mcp?sse_kind=observer with and without an MCP session, /ag-ui/events)
   and /events/presence. Every Keeper event is sent through the producer that
   sends it in production, so the topic it carries is the one that producer
   chooses. A session reads a Person Keeper's events only if it is the owner,
   an Operator Keeper's events and operator_snapshot only if it is an Admin
   browser session, and the same holds for replay and after the Admin is
   lowered while connected. A Workspace sentinel sent after the events bounds
   each negative check: the hub keeps one queue per session in send order. *)
let hub_keeper_events_reach_only_their_readers () =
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
    (* The board binds one workspace per process, and every test here has its
       own installation: release a binding an earlier test left, as the play
       events test does, and release ours when done. *)
    Fun.protect ~finally:Masc.Board.reset_global_for_test
    @@ fun () ->
    Fun.protect ~finally:Masc.Board_dispatch.reset_for_test
    @@ fun () ->
    Masc.Board.reset_global_for_test ();
    Masc.Board_dispatch.reset_for_test ();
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
        with_unified_router ~t ~sw ~state (fun router ->
          (* Admin (lowered later), a second Admin, the owner and another Member. *)
          let admin = fresh_browser () in
          Alcotest.(check int)
            "Admin signs in"
            200
            (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:901).status;
          let admin_csrf = csrf_of t admin in
          let admin_id = User_id.to_string (user_of t admin) in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":902}|})
          in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":903}|})
          in
          let owner = fresh_browser () in
          Alcotest.(check int) "the owner joins" 200 (sign_in t owner ~user_id:902).status;
          let owner_csrf = csrf_of t owner in
          let other = fresh_browser () in
          Alcotest.(check int) "another Member joins" 200 (sign_in t other ~user_id:903).status;
          let other_csrf = csrf_of t other in
          let invite_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/invites"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:{|{"role":"admin"}|}
          in
          Alcotest.(check int) ("issue a second Admin invite: " ^ invite_reply.body) 200 invite_reply.status;
          let second_invite =
            match member "link" invite_reply with
            | Some (`String link) ->
              (match String.split_on_char '#' link with
               | [ _; token ] -> token
               | _ -> Alcotest.failf "unexpected invite link %S" link)
            | _ -> Alcotest.failf "no link in %S" invite_reply.body
          in
          let second_admin = fresh_browser () in
          Alcotest.(check int)
            "a second Admin joins"
            200
            (sign_in ~fields:[ "invite", second_invite ] t second_admin ~user_id:904).status;
          let second_admin_csrf = csrf_of t second_admin in
          let pat_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/pats"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:
                {|{"scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state","use_tool"]},"expires_at_ms":null}|}
          in
          Alcotest.(check int) ("issue an Admin PAT: " ^ pat_reply.body) 200 pat_reply.status;
          let admin_pat =
            match member "token" pat_reply with
            | Some (`String token) -> token
            | _ -> Alcotest.failf "no PAT token in %S" pat_reply.body
          in
          (* The owner's Person Keeper and an Operator Keeper. *)
          let owned_name = "kp-hub-topic-owned" and fleet_name = "op-hub-topic-fleet" in
          let owner_uid = user_of t owner in
          (match
             Z.commit
               t.routes.R.zone
               { Z.author = Authz_records.Author.Authenticated (Principal.Human owner_uid)
               ; kind = Authz_record.Kind.Keeper
               ; body =
                   get_ok
                     (Authz_keeper_event.to_body
                        (Authz_keeper_event.Made
                           { keeper_id = get_ok (Keeper_id.of_string "hub-topic-owned")
                           ; user_id = owner_uid
                           ; engine_name = get_ok (Engine_name.of_string owned_name)
                           ; policy_id = get_ok (Policy_id.of_string "hub-topic-policy")
                           ; turn_scope = Authorization_scope.all
                           }))
               }
           with
           | Ok (_ : Z.committed) -> ()
           | Error err -> Alcotest.failf "keeper commit failed: %s" (Z.error_detail err));
          (match
             Authz_keeper.register_operator
               t.routes.R.zone
               ~author:Authz_records.Author.Local_operator
               (get_ok (Engine_name.of_string fleet_name))
           with
           | Ok () -> ()
           | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
          (* Streams. *)
          let sse_accept = [ "Accept", "text/event-stream" ] in
          let as_browser browser = ("Origin", same_origin) :: sse_accept @ cookie_headers browser in
          let as_pat = ("Authorization", "Bearer " ^ admin_pat) :: sse_accept in
          let open_stream ~label ~headers path =
            let output, drain = open_exchange ~authority router ~meth:"GET" ~path ~headers ~body:"" in
            Alcotest.(check bool) (label ^ " stays open") false (drain ());
            let reply = parse (Buffer.contents output) in
            Alcotest.(check int) (label ^ " is admitted") 200 reply.status;
            label, reply, output, drain
          in
          let observer label headers = open_stream ~label:(label ^ " observer") ~headers "/mcp?sse_kind=observer" in
          let mcp_session browser csrf client =
            let init =
              send_async
                ~clock
                browser
                router
                ~meth:"POST"
                ~path:"/mcp"
                ~headers:
                  ([ "Content-Type", "application/json"
                   ; "Accept", "application/json, text/event-stream"
                   ]
                   @ changing ~csrf ())
                ~body:
                  (rpc
                     ~id:1
                     "initialize"
                     ~params:
                       (`Assoc
                          [ "protocolVersion", `String "2025-06-18"
                          ; "capabilities", `Assoc []
                          ; "clientInfo", `Assoc [ "name", `String client; "version", `String "1" ]
                          ]))
                ()
            in
            Alcotest.(check int) (client ^ " initializes MCP: " ^ init.body) 200 init.status;
            match all "mcp-session-id" init with
            | [ session_id ] -> session_id
            | [] | _ :: _ :: _ -> Alcotest.failf "%s got no single MCP session id" client
          in
          let session_observer label browser csrf =
            let session_id = mcp_session browser csrf label in
            open_stream
              ~label:(label ^ " session observer")
              ~headers:(("Mcp-Session-Id", session_id) :: as_browser browser)
              "/mcp?sse_kind=observer"
          in
          (* /ag-ui/events and /events/presence back a hub session only for a
             known MCP session, so each stream rides on its own initialized one;
             sharing one with the session observer would replace that client. *)
          let on_own_session ~label browser csrf path =
            let session_id = mcp_session browser csrf label in
            open_stream ~label ~headers:(("Mcp-Session-Id", session_id) :: as_browser browser) path
          in
          let agui label browser csrf = on_own_session ~label:(label ^ " AG-UI") browser csrf "/ag-ui/events" in
          let presence label browser csrf =
            on_own_session ~label:(label ^ " presence") browser csrf "/events/presence"
          in
          let owner_observer = observer "owner" (as_browser owner) in
          let other_observer = observer "other Member" (as_browser other) in
          let admin_observer = observer "Admin" (as_browser admin) in
          let pat_observer = observer "Admin PAT" as_pat in
          let observers =
            [ `Owner, owner_observer
            ; `Owner, session_observer "owner" owner owner_csrf
            ; `Owner, agui "owner" owner owner_csrf
            ; `Other, other_observer
            ; `Other, session_observer "other Member" other other_csrf
            ; `Other, agui "other Member" other other_csrf
            ; `Admin, admin_observer
            ; `Admin, agui "Admin" admin admin_csrf
            ; `Admin_pat, pat_observer
            ]
          in
          let presences =
            [ `Owner, presence "owner" owner owner_csrf
            ; `Other, presence "other Member" other other_csrf
            ; `Admin, presence "Admin" admin admin_csrf
            ]
          in
          let await (label, _, output, drain) marker =
            match
              Eio.Time.with_timeout clock 10.0 (fun () ->
                let rec wait () =
                  ignore (drain () : bool);
                  if contains ~sub:marker (Buffer.contents output) then Ok ()
                  else (
                    Eio.Fiber.yield ();
                    wait ())
                in
                wait ())
            with
            | Ok () -> ()
            | Error `Timeout -> Alcotest.failf "%s never received %s" label marker
          in
          let rec frames text =
            match split_once ~on:"\n\n" text with
            | None -> [ text ]
            | Some (frame, rest) -> frame :: frames rest
          in
          let frames_with (_, _, output, _) parts =
            List.filter
              (fun frame -> List.for_all (fun sub -> contains ~sub frame) parts)
              (frames (Buffer.contents output))
          in
          let saw stream parts = frames_with stream parts <> [] in
          let sentinel marker =
            Masc.Sse.broadcast_to
              ~about:Masc.Sse.About.Workspace
              Masc.Sse.Observers
              (`Assoc
                 [ "type", `String "workspace_dataset_changed"
                 ; "dataset", `String "goals"
                 ; "marker", `String marker
                 ])
          in
          (* The events, each from the producer that sends it in production. *)
          let cursor_id = Masc.Sse.current_id () in
          Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:owned_name ();
          Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:fleet_name ();
          ignore
            (Masc.Keeper_approval_queue_projection.record_pending
               ~call_summary:None
               { Keeper_approval_queue_rules_types.id = "hub-topic-approval"
               ; keeper_name = owned_name
               ; tool_name = "hub_topic_tool"
               ; input_hash = "hub-topic-input"
               ; input = `Assoc []
               ; sequence = 1
               ; requested_at = 1.0
               ; turn_id = None
               ; origin = Keeper_approval_origin.unavailable
               ; request_context = None
               ; observation = None
               ; task_id = None
               ; goal_id = None
               ; continuation_channel = Keeper_continuation_channel.unrouted "hub topic test"
               ; audit_base_path = t.base
               ; summary_status = Keeper_approval_queue_rules_types.Summary_not_requested
               ; exact_attempt = Keeper_approval_queue_rules_types.Exact_unbound
               ; summary_attempt_disposition = Keeper_approval_queue_rules_types.Summary_attempt_ready
               });
          let registry = Fusion_run_registry.create () in
          Fusion_run_registry.register_running
            registry
            ~run_id:"hub-topic-fusion"
            ~keeper:owned_name
            ~preset:"default"
            ~roster:Fusion_types.preset_roster
            ~topology:Fusion_types.Simple
            ~started_at:1.0;
          Masc.Fusion_sink.broadcast_run_status ~registry ~run_id:"hub-topic-fusion";
          Masc.Workspace_dataset_event.announce
            (Masc.Workspace_dataset_event.Keeper_metrics { keeper = owned_name });
          Masc.Keeper_registry_broadcast.composite_changed ~base_path:t.base ~name:owned_name ~ts_unix:1.0;
          let after_events = "hub-topic-after-events" in
          sentinel after_events;
          let presence_marker = "hub-topic-presence-sentinel" in
          Masc.Sse.broadcast_presence
            ~about:Masc.Sse.About.Workspace
            (`Assoc [ "type", `String presence_marker ]);
          let owned_events =
            [ "the owner's Keeper chat row", [ "keeper_chat_appended"; owned_name ]
            ; "the owner's Keeper approval", [ "approval:pending"; owned_name ]
            ; "the owner's Keeper fusion status", [ "fusion_run_status"; owned_name ]
            ; "the owner's Keeper metrics dataset", [ "workspace_dataset_changed"; owned_name ]
            ; "the owner's Keeper composite", [ "keeper_composite_changed"; owned_name ]
            ]
          in
          let fleet_chat = [ "keeper_chat_appended"; fleet_name ] in
          List.iter
            (fun (who, ((label, _, _, _) as stream)) ->
              await stream after_events;
              List.iter
                (fun (event, parts) ->
                  Alcotest.(check bool)
                    (Printf.sprintf "%s: %s" label event)
                    (match who with
                     | `Owner -> true
                     | `Other | `Admin | `Admin_pat -> false)
                    (saw stream parts))
                owned_events;
              Alcotest.(check bool)
                (label ^ ": the Operator Keeper's chat row")
                (match who with
                 | `Admin -> true
                 | `Owner | `Other | `Admin_pat -> false)
                (saw stream fleet_chat))
            observers;
          List.iter
            (fun (who, ((label, _, _, _) as stream)) ->
              await stream presence_marker;
              Alcotest.(check bool)
                (label ^ ": the owner's Keeper composite")
                (match who with
                 | `Owner -> true
                 | `Other | `Admin -> false)
                (saw stream [ "keeper_composite_changed"; owned_name ]))
            presences;
          (* operator_snapshot goes to the observers of this workspace instance:
             the Admin browser session reads it, a Member and an Admin PAT do not. *)
          Server_dashboard_http_core_snapshot_refresh.start_operator_snapshot_refresh_loop
            ~state ~sw ~clock ~mono_clock;
          await admin_observer "operator_snapshot";
          let after_snapshot = "hub-topic-after-snapshot" in
          sentinel after_snapshot;
          List.iter
            (fun ((label, _, _, _) as stream) ->
              await stream after_snapshot;
              Alcotest.(check bool) (label ^ ": operator_snapshot") false (saw stream [ "operator_snapshot" ]))
            [ owner_observer; other_observer; pat_observer ];
          (* Replay: a session that comes back with its cursor reads the same. *)
          let cursor_of (label, (reply : reply), _, _) =
            match Sse_wire.decode_observer_response reply.headers with
            | Ok (handshake : Sse_wire.observer_handshake) ->
              ({ instance_id = handshake.instance_id; event_id = cursor_id } : Sse_wire.observer_cursor)
            | Error detail -> Alcotest.failf "%s handshake: %s" label detail
          in
          List.iter
            (fun (who, browser, ((label, _, _, _) as stream)) ->
              let resumed =
                open_stream
                  ~label:(label ^ " resumed")
                  ~headers:(Sse_wire.observer_cursor_headers (Some (cursor_of stream)) @ as_browser browser)
                  "/mcp?sse_kind=observer"
              in
              await resumed after_events;
              Alcotest.(check bool)
                (label ^ " resumed: the owner's Keeper chat row")
                (match who with
                 | `Owner -> true
                 | `Other -> false)
                (saw resumed [ "keeper_chat_appended"; owned_name ]);
              Alcotest.(check bool)
                (label ^ " resumed: the owner's Keeper approval")
                (match who with
                 | `Owner -> true
                 | `Other -> false)
                (saw resumed [ "approval:pending"; owned_name ]))
            [ `Owner, owner, owner_observer; `Other, other, other_observer ];
          (* Lowered while connected: the next Operator Keeper event does not reach
             the first Admin's session. *)
          let lowered =
            send
              second_admin
              router
              ~meth:"POST"
              ~path:("/api/v1/auth/members/" ^ admin_id ^ "/revoke-admin")
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:second_admin_csrf ())
              ~body:{|{"cause":"operational"}|}
          in
          Alcotest.(check int) ("the second Admin lowers the first: " ^ lowered.body) 200 lowered.status;
          Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:fleet_name ();
          let after_lowering = "hub-topic-after-lowering" in
          sentinel after_lowering;
          await admin_observer after_lowering;
          Alcotest.(check int)
            "the lowered Admin read only the Operator Keeper row sent before it was lowered"
            1
            (List.length (frames_with admin_observer fleet_chat))))))
;;

let () =
  Alcotest.run
    "server_login_http"
    [ ( "login"
      , [ Alcotest.test_case "a browser signs in, acts and signs out" `Quick a_browser_signs_in_acts_and_signs_out
        ; Alcotest.test_case "the preview follows a login" `Quick the_preview_follows_a_login
        ; Alcotest.test_case
            "a binding whose model was removed is unavailable"
            `Quick
            a_binding_whose_model_was_removed_is_unavailable
        ; Alcotest.test_case
            "subscription models pass the execution declaration checks"
            `Quick
            subscription_models_pass_execution_declarations
        ; Alcotest.test_case
            "a client binding that suppresses parallel calls is withheld"
            `Quick
            a_client_binding_that_suppresses_parallel_calls_is_withheld
        ; Alcotest.test_case
            "preview return_to validation and loopback HTTP diagnostic"
            `Quick
            preview_return_to_and_http_diagnostic
        ; Alcotest.test_case "cookie diagnostic uses the browser origin" `Quick
            cookie_diagnostic_uses_browser_origin
        ; Alcotest.test_case "a PAT acts until it is revoked" `Quick a_pat_acts_until_it_is_revoked
        ; Alcotest.test_case "a person calls MCP" `Quick a_person_calls_mcp
        ; Alcotest.test_case
            "a listen opened while the engine starts hears the tools change"
            `Quick
            a_listen_opened_while_the_engine_starts_hears_the_tools_change
        ; Alcotest.test_case "a person keeps Keepers over MCP" `Quick a_person_keeps_keepers_over_mcp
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
        ; Alcotest.test_case "a person removes a key account" `Quick a_person_removes_a_key_account
        ; Alcotest.test_case "a person registers a key" `Quick a_person_registers_a_key
        ; Alcotest.test_case "an HTTP provider key over the routes" `Quick an_http_provider_key_over_the_routes
        ; Alcotest.test_case "a stopped zone" `Quick a_stopped_zone_answers_no_person
        ; Alcotest.test_case
            "the request that meets a moved log"
            `Quick
            the_request_that_meets_a_moved_log_names_no_path
        ; Alcotest.test_case "what the server reads" `Quick what_the_server_reads
        ; Alcotest.test_case "the route table" `Quick the_route_table
        ; Alcotest.test_case "the query credential" `Quick the_query_credential
        ; Alcotest.test_case "member lifecycle over HTTP" `Quick member_lifecycle_over_http
        ; Alcotest.test_case
            "dashboard bridge RBAC and cookie-SSE matrix"
            `Quick
            dashboard_bridge_rbac_and_sse_matrix
        ; Alcotest.test_case
            "dashboard bridge live engine regressions"
            `Quick
            dashboard_bridge_live_engine_regressions
        ; Alcotest.test_case "browser operator broadcasts keep authenticated provenance"
            `Quick browser_operator_broadcast_provenance
        ; Alcotest.test_case "account observer closes on same-path replacement" `Quick
            account_observer_retires_with_workspace
        ; Alcotest.test_case "who-am-I carries the observer position" `Quick
            whoami_carries_the_observer_position
        ; Alcotest.test_case
            "account observer events reach only the people who may read them"
            `Quick
            account_observer_events_reach_only_their_readers
        ; Alcotest.test_case
            "a member reads what the workspace shares"
            `Quick
            a_member_reads_what_the_workspace_shares
        ; Alcotest.test_case
            "a member's Keeper receives a Direct post"
            `Quick
            a_member_keeper_receives_a_direct_post
        ; Alcotest.test_case
            "unified RBAC D1/D2/D3/D4 and #55931 Keeper subpath privacy matrix"
            `Quick
            unified_rbac_d1_d2_d3_d4_matrix
        ; Alcotest.test_case
            "startup MCP initialize hands off owned session to ready engine"
            `Quick
            startup_mcp_initialize_session_handoff_to_ready_engine
        ; Alcotest.test_case
            "play events SSE re-validates and expires Session, PAT, Service, and Player bindings"
            `Quick
            play_events_sse_binding_revocation_and_expiry
        ; Alcotest.test_case
            "local-operator setup resume configuration directory authorization and MCP PAT issuance"
            `Quick
            local_operator_setup_resume_config_directory_authorization
        ; Alcotest.test_case
            "hub Keeper events reach only the people who may read that Keeper"
            `Quick
            hub_keeper_events_reach_only_their_readers
        ] )
    ]
;;
