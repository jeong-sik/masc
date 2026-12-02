(* The shared Board, wiki, artifact and attachment routes over the server's HTTP/1 router
   (RFC accounts-read-a-running-installation 3.1, 3.2 and 6): which credentials are
   let in, that an Admin and a Reader get one answer, that the answer is not
   cached and carries no CORS header, that no other route of the table asks for
   a permission a Reader has, and that /mcp refuses a Reader. *)

open Alcotest
open Masc
module Router = Http_server_eio.Router
module U = Yojson.Safe.Util

let () = Mirage_crypto_rng_unix.use_default ()
let () = Random.self_init ()

(* ---- the route table ---- *)

let shared_paths =
  [ "/api/v1/shared/board/posts"
  ; "/api/v1/shared/board/posts/"
  ; "/api/v1/shared/board/hearths"
  ; "/api/v1/shared/board/sub-boards"
  ; "/api/v1/shared/board/sub-boards/"
  ; "/api/v1/shared/wiki"
  ; "/api/v1/shared/wiki/search"
  ; "/api/v1/shared/wiki/"
  ; "/api/v1/shared/artifacts"
  ; "/api/v1/shared/artifacts/"
  ; "/api/v1/shared/attachments/"
  ]
;;

let with_full_route_table f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  f
    (Server_routes_http.make_routes
       ~port:0
       ~host:"127.0.0.1"
       ~sw
       ~clock:(Eio.Stdenv.clock env))
;;

let asks_for_can_read_shared (route : Router.route) =
  match route.Router.access with
  | Route_access.Token_permission Masc_domain.CanReadShared -> true
  | _ -> false
;;

let test_only_the_shared_routes_ask_for_can_read_shared () =
  with_full_route_table
  @@ fun routes ->
  let asking = List.filter asks_for_can_read_shared (Router.routes routes) in
  check
    (list string)
    "the routes that ask for CanReadShared"
    (List.sort String.compare shared_paths)
    (List.sort
       String.compare
       (List.map (fun (route : Router.route) -> route.Router.path) asking));
  List.iter
    (fun (route : Router.route) ->
       check
         bool
         (route.Router.path ^ " answers GET only")
         true
         (route.Router.methods = [ `GET ]))
    asking
;;

let refuses_a_reader ~path permission =
  check
    bool
    (Printf.sprintf
       "%s asks for %s, which a Reader lacks"
       path
       (Masc_domain.show_permission permission))
    false
    (Masc_domain.has_permission Masc_domain.Reader permission)
;;

(* RFC 6, third row. Every kind of access is named, so a new kind does not
   compile until this test says what a Reader meets there. *)
let test_no_other_route_admits_a_reader () =
  with_full_route_table
  @@ fun routes ->
  List.iter
    (fun (route : Router.route) ->
       let path = route.Router.path in
       match route.Router.access with
       | Route_access.Token_permission Masc_domain.CanReadShared -> ()
       | Route_access.Permission permission
       | Route_access.Token_permission permission
       | Route_access.Private_token_permission permission ->
         refuses_a_reader ~path permission
       | Route_access.Read_auth | Route_access.Public_read Route_access.Credential_when_strict
         -> refuses_a_reader ~path Masc_domain.CanReadState
       | Route_access.Tool { tool_name }
       | Route_access.Tool_observation { tool_name }
       | Route_access.Tool_actor { tool_name } ->
         (match
            Auth.authorize_tool_for_role
              ~agent_name:Auth_login.shared_reader_name
              ~role:Masc_domain.Reader
              ~tool_name
          with
          | Error _ -> ()
          | Ok () -> failf "%s lets a Reader call the tool %s" path tool_name)
       (* These do not turn on what the credential may do. The first two are open
          to every caller, so a credential adds nothing. The person kinds belong
          to the accounts of a multi-account server. A self-authenticated route
          judges the caller in its own handler, which this test does not reach:
          /mcp is checked below. *)
       | Route_access.Always_public
       | Route_access.Public_read Route_access.Open_when_strict
       | Route_access.Manage_own_provider
       | Route_access.Manage_own_keeper
       | Route_access.Self_authenticated (_ : Route_access.self_authenticated_reason) -> ())
    (Router.routes routes)
;;

(* ---- one installation with authentication on ---- *)

let authority_of host =
  match Server_request_authority.of_host_port ~host ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> failf "failed to construct the request authority of %s" host
;;

type response =
  { status : int
  ; headers : (string * string) list
  ; body : string
  }

let parse_response raw =
  let separator = "\r\n\r\n" in
  let rec find index =
    if index + String.length separator > String.length raw
    then failf "no end of headers in %S" raw
    else if String.sub raw index (String.length separator) = separator
    then index
    else find (index + 1)
  in
  let split = find 0 in
  let head = String.sub raw 0 split in
  let body =
    String.sub
      raw
      (split + String.length separator)
      (String.length raw - split - String.length separator)
  in
  match List.map String.trim (String.split_on_char '\n' head) with
  | status_line :: header_lines ->
    let status =
      match String.split_on_char ' ' status_line with
      | _ :: code :: _ -> int_of_string code
      | _ -> failf "no status in %S" status_line
    in
    let headers =
      List.filter_map
        (fun line ->
           match String.index_opt line ':' with
           | None -> None
           | Some i ->
             let name = String.lowercase_ascii (String.sub line 0 i) in
             let value =
               String.trim (String.sub line (i + 1) (String.length line - i - 1))
             in
             Some (name, value))
        header_lines
    in
    { status; headers; body }
  | [] -> failf "empty response %S" raw
;;

let dispatch ?token ?range router path =
  Server_request_authority.with_current (authority_of "127.0.0.1") (fun () ->
    let output = Buffer.create 256 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
    in
    let authorization =
      Option.fold
        ~none:""
        ~some:(fun token -> "Authorization: Bearer " ^ token ^ "\r\n")
        token
    in
    let range =
      Option.fold ~none:"" ~some:(fun value -> "Range: " ^ value ^ "\r\n") range
    in
    let raw_request =
      Printf.sprintf
        "GET %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nOrigin: http://127.0.0.1:8935\r\n%s%s\r\n"
        path
        authorization
        range
    in
    let input =
      Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request
    in
    ignore
      (Httpun.Server_connection.read_eof
         connection
         input
         ~off:0
         ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
               Buffer.add_string
                 output
                 (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
               total + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok bytes);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    parse_response (Buffer.contents output))
;;

let remove_tree path =
  let rec go path =
    match Unix.lstat path with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> go (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    | _ -> Unix.unlink path
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  in
  go path
;;

let rec mkdir_p dir =
  if not (Sys.file_exists dir)
  then (
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755)
;;

(* [Server_auth.http_auth_strict_enabled] reads these variables, and a shell that
   exports a public [MASC_HTTP_BASE_URL] turns strict auth on by itself. The test
   pins all three. A variable that was unset cannot be unset again, so it is left
   empty, which every reader treats as unset. *)
let with_http_environment ~strict f =
  let bindings =
    [ "MASC_HTTP_AUTH_STRICT", string_of_bool strict
    ; "MASC_HOST", "127.0.0.1"
    ; "MASC_HTTP_BASE_URL", "http://127.0.0.1:8935"
    ]
  in
  let previous = List.map (fun (name, _) -> name, Sys.getenv_opt name) bindings in
  List.iter (fun (name, value) -> Unix.putenv name value) bindings;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (name, old) -> Unix.putenv name (Option.value old ~default:""))
        previous)
    f
;;

type installation =
  { base_path : string
  ; state : Mcp_server.server_state
  ; env : Eio_unix.Stdenv.base
  ; sw : Eio.Switch.t
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; router : Router.t
  ; worker : string
  ; player : string
  ; admin : string
  ; reader : string
  ; reader_token_file : string
  ; chosen_post_id : string
  ; other_post_id : string
  ; chosen_artifact_id : string
  ; chosen_attachment_id : string
  }

let chosen_hearth = "open"
let chosen_marker = "CHOSEN-HEARTH-MARKER"
let other_marker = "OTHER-HEARTH-MARKER"
let chosen_page = "chosen-page"

let chosen_share =
  Printf.sprintf
    "[share]\nboard_hearths = [\"%s\"]\nwiki_pages = [\"%s\"]\n"
    chosen_hearth
    chosen_page
;;

let write_runtime_toml ~base_path text =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let write_wiki_page ~base_path slug =
  let line text = Result.get_ok (Wiki_page.Line.of_string text) in
  let path = Tool_wiki.page_path ~base_path slug in
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel ->
    Out_channel.output_string
      channel
      (Wiki_page.render_page
         { Wiki_page.title = line "Release runbook"
         ; summary = line "How a release goes out"
         ; source = Wiki_page.Research
         ; author = line "alice"
         ; created = line "2026-12-01"
         ; revision = 1
         ; tags = []
         }
         ~updated:(line "2026-12-01")
         ~body:"Release one build at a time.\n"))
;;

let publish_artifact ~base_path =
  let request =
    match
      Published_artifact.request_of_json
        (`Assoc
          [ "title", `String "Release report"
          ; "summary", `String "What went out"
          ; "format", `String "markdown"
          ; "content", `String "One release went out."
          ])
    with
    | Ok request -> request
    | Error message -> fail message
  in
  match Published_artifact_store.publish ~base_path ~author:"alice" request with
  | Ok (artifact, _) -> artifact.Published_artifact.id
  | Error error -> fail (Published_artifact_store.error_message error)
;;

let attachment_bytes = "GIF89a\001\000\001\000\000\000\000;chosen picture"

let put_attachment ~base_path =
  match
    Attachment_store.put
      ~origin:Attachment_store.User_upload
      ~created_by:"alice"
      ~retention:Attachment_store.Durable
      (Attachment_store.create ~base_path)
      ~bytes:attachment_bytes
  with
  | Ok meta -> meta.Attachment_store.id
  | Error error -> fail (Attachment_store.put_error_to_string error)
;;

let create_post ~hearth ~title ~attachment_ids =
  match
    Board_dispatch.create_post
      ~author:"alice"
      ~content:(title ^ " body")
      ~title
      ~post_kind:Board.Human_post
      ~visibility:Board.Public
      ~hearth
      ~attachment_ids
      ()
  with
  | Ok post -> post
  | Error error -> fail (Board.Post_publication_failure.to_string error)
;;

let id_of (post : Board.post) = Board.Post_id.to_string post.id

(* A server state with bearer authentication on, a token for each role, and a
   Board with one post in the hearth [open] and one in [other]. [share] is the
   text of runtime.toml; with [None] there is no file. The settings are read
   once for each base path, so the file is written before the first request. *)
let with_installation_sharing ~share ~strict f =
  with_http_environment ~strict
  @@ fun () ->
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-shared-routes-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir base_path 0o700;
  Unix.putenv "MASC_BASE_PATH" base_path;
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Server_startup_state.For_testing.restore previous_startup;
      Server_auth.For_testing.restore_server_state previous_state;
      remove_tree base_path)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Eio.Switch.run
       @@ fun sw ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Fun.protect ~finally:Fs_compat.clear_fs
       @@ fun () ->
       let state = Mcp_server.For_testing.create_state ~base_path in
       ignore (Workspace.init (Mcp_server.workspace_config state) ~agent_name:(Some "test"));
       Server_auth.For_testing.restore_server_state (Some state);
       (match Server_startup_state.mark_state_ready () with
        | Ok () -> ()
        | Error error -> fail (Server_startup_state.state_ready_error_to_string error));
       Auth.save_auth_config
         base_path
         { Masc_domain.default_auth_config with enabled = true; require_token = true };
       let token ~agent_name ~role =
         match Auth.create_token base_path ~agent_name ~role with
         | Ok (token, _) -> token
         | Error error -> fail (Masc_domain.masc_error_to_string error)
       in
       let reader_token_file, reader =
         match Auth_login.mint_shared_reader ~base_path with
         | Error error -> fail (Masc_domain.masc_error_to_string error)
         | Ok token_file ->
           (match
              Auth_login.read_persisted_token
                ~base_path
                ~agent_name:Auth_login.shared_reader_name
            with
            | Some token -> token_file, token
            | None -> fail "no shared-reader token was persisted")
       in
       (* The given text ends in its [share] table, so the artifact joins it. *)
       let chosen_artifact_id = publish_artifact ~base_path in
       Option.iter
         (fun text ->
            write_runtime_toml
              ~base_path
              (text ^ Printf.sprintf "artifacts = [\"%s\"]\n" chosen_artifact_id))
         share;
       write_wiki_page ~base_path chosen_page;
       Board.reset_global_for_test ();
       Board_dispatch.reset_for_test ();
       Result.get_ok
         (Board_dispatch.init_jsonl
            ~base_path
            ~recipient_lookup:Recipient_lookup.none_declared
            ());
       let chosen_attachment_id = put_attachment ~base_path in
       let chosen_post =
         create_post
           ~hearth:chosen_hearth
           ~title:chosen_marker
           ~attachment_ids:[ chosen_attachment_id ]
       in
       let other_post = create_post ~hearth:"other" ~title:other_marker ~attachment_ids:[] in
       f
         { base_path
         ; state
         ; env
         ; sw
         ; clock = Eio.Stdenv.clock env
         ; router =
             Router.create ()
             |> Server_shared_board_http.add_routes
             |> Server_shared_wiki_http.add_routes
             |> Server_shared_artifact_http.add_routes
             |> Server_shared_attachment_http.add_routes
         ; worker = token ~agent_name:"route-worker" ~role:Masc_domain.Worker
         ; player = token ~agent_name:"route-player" ~role:Masc_domain.Player
         ; admin = token ~agent_name:"route-admin" ~role:Masc_domain.Admin
         ; reader
         ; reader_token_file
         ; chosen_post_id = id_of chosen_post
         ; other_post_id = id_of other_post
         ; chosen_artifact_id
         ; chosen_attachment_id
         })
;;

let with_installation ~strict f =
  with_installation_sharing ~share:(Some chosen_share) ~strict f
;;

let contains haystack needle =
  let needle_length = String.length needle
  and haystack_length = String.length haystack in
  let rec from index =
    index + needle_length <= haystack_length
    && (String.equal (String.sub haystack index needle_length) needle || from (index + 1))
  in
  needle_length = 0 || from 0
;;

let titles_of body =
  Yojson.Safe.from_string body
  |> U.member "posts"
  |> U.to_list
  |> List.map (fun post -> U.to_string (U.member "title" post))
;;

let hearth_names_of body =
  Yojson.Safe.from_string body
  |> U.member "hearths"
  |> U.to_list
  |> List.map (fun hearth -> U.to_string (U.member "name" hearth))
;;

let paths_of installation =
  [ "/api/v1/shared/board/posts"
  ; "/api/v1/shared/board/posts/" ^ installation.chosen_post_id
  ; "/api/v1/shared/board/hearths"
  ; "/api/v1/shared/board/sub-boards"
  ; "/api/v1/shared/wiki"
  ; "/api/v1/shared/wiki/search?q=release"
  ; "/api/v1/shared/wiki/" ^ chosen_page
  ; "/api/v1/shared/artifacts"
  ; "/api/v1/shared/artifacts/" ^ installation.chosen_artifact_id
  ; "/api/v1/shared/attachments/" ^ installation.chosen_attachment_id
  ]
;;

(* The wiki answers carry the time they were made; everything else of two
   answers is compared. *)
let without_the_time body =
  match Yojson.Safe.from_string body with
  | `Assoc fields ->
    Yojson.Safe.to_string (`Assoc (List.remove_assoc "generated_at_unix" fields))
  | json -> Yojson.Safe.to_string json
  (* The attachment route answers bytes. *)
  | exception Yojson.Json_error _ -> body
;;

let test_who_is_let_in ~strict () =
  with_installation ~strict
  @@ fun installation ->
  List.iter
    (fun path ->
       let status ?token () = (dispatch ?token installation.router path).status in
       check int (path ^ ": no credential") 401 (status ());
       check int (path ^ ": a token nobody holds") 401 (status ~token:"not-a-token" ());
       check int (path ^ ": a Worker") 403 (status ~token:installation.worker ());
       check int (path ^ ": a Player") 403 (status ~token:installation.player ());
       let admin = dispatch ~token:installation.admin installation.router path in
       let reader = dispatch ~token:installation.reader installation.router path in
       check int (path ^ ": an Admin") 200 admin.status;
       check int (path ^ ": a Reader") 200 reader.status;
       check
         string
         (path ^ ": an Admin and a Reader get one answer")
         (without_the_time admin.body)
         (without_the_time reader.body);
       check
         bool
         (path ^ ": not cached")
         true
         (List.mem ("cache-control", "private, no-store") reader.headers);
       check
         bool
         (path ^ ": no CORS header")
         false
         (List.exists
            (fun (name, _) -> String.starts_with ~prefix:"access-control-" name)
            reader.headers))
    (paths_of installation)
;;

let test_the_attachment_route_serves_the_stored_bytes () =
  with_installation ~strict:true
  @@ fun installation ->
  let path = "/api/v1/shared/attachments/" ^ installation.chosen_attachment_id in
  let ask ?range path =
    dispatch ~token:installation.reader ?range installation.router path
  in
  let whole = ask path in
  check int "the whole attachment" 200 whole.status;
  check string "its bytes" attachment_bytes whole.body;
  check
    bool
    "its media type"
    true
    (List.mem ("content-type", "image/gif") whole.headers);
  let part = ask ~range:"bytes=0-5" path in
  check int "a range" 206 part.status;
  check string "the first six bytes" "GIF89a" part.body;
  check
    string
    "a query changes no byte"
    attachment_bytes
    (ask (path ^ "?max_px=160&format=png&poster=1")).body;
  let meta = ask (path ^ "/meta") in
  check int "no metadata path" 404 meta.status;
  check
    bool
    "and its answer is not cached"
    true
    (List.mem ("cache-control", "private, no-store") meta.headers)
;;

let test_the_answer_holds_the_chosen_hearth_only () =
  with_installation ~strict:true
  @@ fun installation ->
  let answer path = dispatch ~token:installation.reader installation.router path in
  check
    (list string)
    "the list shows the chosen post only"
    [ chosen_marker ]
    (titles_of (answer "/api/v1/shared/board/posts").body);
  let listed_post =
    (answer "/api/v1/shared/board/posts").body
    |> Yojson.Safe.from_string
    |> U.member "posts"
    |> U.index 0
  in
  check
    (list string)
    "and its attachment, read from this installation's store"
    [ installation.chosen_attachment_id ]
    (U.member "attachments" listed_post
     |> U.to_list
     |> List.map (fun entry -> U.to_string (U.member "id" entry)));
  check
    (list string)
    "the hearths name the chosen one only"
    [ chosen_hearth ]
    (hearth_names_of (answer "/api/v1/shared/board/hearths").body);
  check
    int
    "the chosen post is found"
    200
    (answer ("/api/v1/shared/board/posts/" ^ installation.chosen_post_id)).status;
  let other = answer ("/api/v1/shared/board/posts/" ^ installation.other_post_id) in
  check int "a post of another hearth is not found" 404 other.status;
  check bool "and the answer does not say what it held" false (contains other.body other_marker)
;;

let test_nothing_is_shown_without_a_share_table () =
  with_installation_sharing ~share:None ~strict:true
  @@ fun installation ->
  let answer path = dispatch ~token:installation.reader installation.router path in
  let posts = answer "/api/v1/shared/board/posts" in
  check int "the list answers" 200 posts.status;
  check (list string) "the list is empty" [] (titles_of posts.body);
  let hearths = answer "/api/v1/shared/board/hearths" in
  check int "the hearths answer" 200 hearths.status;
  check (list string) "no hearth is named" [] (hearth_names_of hearths.body);
  check
    int
    "a post is not found"
    404
    (answer ("/api/v1/shared/board/posts/" ^ installation.chosen_post_id)).status
;;

let test_a_revoked_reader_is_refused_from_the_next_request () =
  with_installation ~strict:true
  @@ fun installation ->
  let path = "/api/v1/shared/board/posts" in
  check int "before" 200 (dispatch ~token:installation.reader installation.router path).status;
  Auth.delete_credential installation.base_path Auth_login.shared_reader_name;
  check int "after" 401 (dispatch ~token:installation.reader installation.router path).status
;;

let test_authentication_off_refuses_every_credential () =
  with_installation ~strict:false
  @@ fun installation ->
  Auth.save_auth_config
    installation.base_path
    { Masc_domain.default_auth_config with enabled = false; require_token = false };
  List.iter
    (fun path ->
       check
         int
         (path ^ ": an Admin token while authentication is off")
         401
         (dispatch ~token:installation.admin installation.router path).status;
       check
         int
         (path ^ ": no credential while authentication is off")
         401
         (dispatch installation.router path).status)
    (paths_of installation)
;;

(* ---- /mcp ---- *)

let mcp_request method_ params =
  Yojson.Safe.to_string
    (`Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int 1
        ; "method", `String method_
        ; "params", params
        ])
;;

(* The dispatcher of /mcp, given the principal its door admits for [token]. The
   two handlers it is given only count the requests that get past its gate. *)
let ask_mcp installation ~token ~reached method_ params =
  let principal =
    match
      Auth.admit_request
        installation.base_path
        ~auth_cfg:(Auth.load_auth_config installation.base_path)
        ~token:(Some token)
        ~internal_keeper_agent:None
    with
    | Ok principal -> principal
    | Error _ -> fail "the door did not admit the credential"
  in
  let handle_call_tool_eio
        ~sw:_
        ~clock:_
        ~profile:_
        ~protocol:_
        ?mcp_session_id:_
        ~bearer:_
        _state
        _id
        _request
    =
    incr reached;
    `Assoc []
  in
  Mcp_server_eio_protocol.handle_request
    ~handle_call_tool_eio
    ~handle_read_resource_eio:(fun ?caller:_ _state _id _params ->
      incr reached;
      `Assoc [])
    ~clock:installation.clock
    ~sw:installation.sw
    ~sender:(Mcp_server_eio_types.Admitted principal)
    installation.state
    (mcp_request method_ params)
;;

let error_code answer =
  match U.member "error" answer with
  | `Assoc _ as error ->
    (match U.member "code" error with
     | `Int code -> Some code
     | _ -> None)
  | _ -> None
;;

(* RFC 3.1: a Reader holds no MCP right. A Worker is let through the same gate,
   so the refusal is the Reader's and not the stub's. *)
let test_a_reader_is_refused_at_mcp () =
  with_installation ~strict:true
  @@ fun installation ->
  let auth_error = Mcp_error_code.to_wire_code Mcp_error_code.Auth_error in
  List.iter
    (fun (method_, params) ->
       let reached = ref 0 in
       check
         (option int)
         (method_ ^ ": a Reader gets an authentication error")
         (Some auth_error)
         (error_code (ask_mcp installation ~token:installation.reader ~reached method_ params));
       check int (method_ ^ ": a Reader does not reach the handler") 0 !reached;
       check
         (option int)
         (method_ ^ ": a Worker passes the gate")
         None
         (error_code (ask_mcp installation ~token:installation.worker ~reached method_ params));
       check int (method_ ^ ": a Worker reaches the handler") 1 !reached)
    [ "tools/call", `Assoc [ "name", `String "masc_status"; "arguments", `Assoc [] ]
    ; "resources/read", `Assoc [ "uri", `String "masc://status" ]
    ]
;;

(* ---- an account server reading this installation ---- *)

(* [router] on loopback, as an account server dials it, while [f] runs. *)
let served_on_loopback installation router f =
  let exception Served in
  try
    Eio.Switch.run
    @@ fun server_sw ->
    let socket =
      Eio.Net.listen
        ~sw:server_sw
        ~reuse_addr:true
        ~backlog:8
        (Eio.Stdenv.net installation.env)
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    let port =
      match Eio.Net.listening_addr socket with
      | `Tcp (_, port) -> port
      | `Unix _ -> fail "not a TCP socket"
    in
    let authority =
      match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port with
      | Ok authority -> authority
      | Error `Malformed -> fail "failed to construct the request authority"
    in
    Eio.Fiber.fork_daemon ~sw:server_sw (fun () ->
      Server_bootstrap_http.serve
        ~sw:server_sw
        ~clock:installation.clock
        ~socket
        ~addr_label:"shared source test"
        ~request_handler:(fun _address (gluten : Httpun.Reqd.t Gluten.Reqd.t) ->
          Server_request_authority.with_current authority (fun () ->
            Router.dispatch
              router
              (Httpun.Reqd.request gluten.Gluten.Reqd.reqd)
              (Http_reqd.of_gluten gluten)));
      `Stop_daemon);
    Eio.Switch.run (fun client_sw ->
      Masc_http_client.with_scoped_pool ~sw:client_sw ~env:installation.env (fun () ->
        f ~port));
    Eio.Switch.fail server_sw Served
  with
  | Served -> ()
;;

(* RFC 6, the two servers. Every question the account server can ask is a route
   of this installation, answered with the token file this installation wrote
   for the shared reader. A token issued again is read with no restart, and a
   revoked one is refused. *)
let test_the_account_server_reads_this_installation () =
  with_installation ~strict:true
  @@ fun installation ->
  let no_query (_ : string) = None in
  let post id =
    match Shared_source.board_post ~query:no_query ~post_id:id with
    | Some request -> request
    | None -> failf "the post id %s was refused" id
  in
  let a_sub_board =
    match Shared_source.board_sub_board ~sub_board_id:"sb-not-there" with
    | Some request -> request
    | None -> fail "a sub-board id was refused"
  in
  let the_wiki_page =
    match Shared_source.wiki_page ~slug:chosen_page with
    | Some request -> request
    | None -> fail "the chosen page name was refused"
  in
  let the_artifact =
    match
      Shared_source.artifact ~revision:None ~id:installation.chosen_artifact_id
    with
    | Some request -> request
    | None -> fail "the chosen artifact id was refused"
  in
  let a_wiki_search =
    match
      Shared_source.wiki_search ~query:(fun name ->
        if String.equal name "q" then Some "release" else None)
    with
    | Some request -> request
    | None -> fail "a search with a word was refused"
  in
  List.iter
    (fun request ->
       let target = Shared_source.target_of_request request in
       check
         int
         (target ^ ": a route that asks for a credential")
         401
         (dispatch installation.router target).status)
    [ Shared_source.board_posts ~query:no_query
    ; post installation.chosen_post_id
    ; Shared_source.board_hearths
    ; Shared_source.board_sub_boards
    ; a_sub_board
    ; Shared_source.wiki_pages ~query:no_query
    ; the_wiki_page
    ; a_wiki_search
    ; Shared_source.artifacts
    ; the_artifact
    ];
  check
    int
    "a path with no route"
    404
    (dispatch installation.router "/api/v1/shared/board/nothing").status;
  served_on_loopback installation installation.router
  @@ fun ~port ->
  let source_reading token_file =
    match
      Shared_source.of_config
        { Masc_domain.url = Printf.sprintf "http://127.0.0.1:%d" port; token_file }
    with
    | Ok source -> source
    | Error refusal -> fail (Shared_source.refusal_to_string refusal)
  in
  let source = source_reading installation.reader_token_file in
  let ask request = Shared_source.fetch source ~clock:installation.clock request in
  (* A copy of the token as it is now. Rotating or revoking does not touch the
     copy, so what refuses it later is the installation and not a missing
     file. *)
  let copy_of_the_token name =
    let copy = Filename.concat installation.base_path name in
    Out_channel.with_open_bin copy (fun channel ->
      Out_channel.output_string
        channel
        (In_channel.with_open_bin installation.reader_token_file In_channel.input_all));
    source_reading copy
  in
  let hearths_through source =
    Shared_source.fetch source ~clock:installation.clock Shared_source.board_hearths
  in
  let refused label source =
    check
      bool
      label
      true
      (match hearths_through source with
       | Error (Shared_source.Unauthorized _) -> true
       | Ok _ | Error (Shared_source.No_such_record | Shared_source.Unavailable _) -> false)
  in
  let answer label request =
    match ask request with
    | Ok json -> Yojson.Safe.to_string json
    | Error (Shared_source.Unauthorized detail | Shared_source.Unavailable detail) ->
      failf "%s: %s" label detail
    | Error Shared_source.No_such_record -> failf "%s: no such record" label
  in
  check
    (list string)
    "the posts of the chosen hearth"
    [ chosen_marker ]
    (titles_of (answer "the posts" (Shared_source.board_posts ~query:no_query)));
  check
    bool
    "the chosen post"
    true
    (contains (answer "the post" (post installation.chosen_post_id)) chosen_marker);
  let add_comment post_id content =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
        ~post_id ~author:"alice" ~content ()
    with
    | Ok comment -> Board.Comment_id.to_string comment.id
    | Error error -> fail (Board.show_board_error error)
  in
  let first_comment = add_comment installation.chosen_post_id "First comment" in
  let cited_comment = add_comment installation.chosen_post_id "Cited comment" in
  let unshared_comment = add_comment installation.other_post_id "Unshared comment" in
  let focused_answer comment_id =
    let query = function
      | "comment_limit" -> Some "1"
      | "comment_focus" -> Some comment_id
      | _ -> None
    in
    let request =
      match Shared_source.board_post ~query ~post_id:installation.chosen_post_id with
      | Some request -> request
      | None -> fail "the chosen post was refused"
    in
    Yojson.Safe.from_string (answer "the focused post" request)
  in
  let comment_ids field json =
    let open Yojson.Safe.Util in
    member field json |> to_list |> List.map (fun row -> member "id" row |> to_string)
  in
  let focused = focused_answer cited_comment in
  check (list string) "numeric page is unchanged" [ first_comment ] (comment_ids "comments" focused);
  check (list string) "cited comment outside page survives relay" [ cited_comment ]
    (comment_ids "comment_context" focused);
  check int "focus does not advance the numeric cursor" 1
    (let open Yojson.Safe.Util in
     member "comment_page" focused |> member "next_offset" |> to_int);
  check (list string) "focus cannot include another post's comment" []
    (comment_ids "comment_context" (focused_answer unshared_comment));
  check
    bool
    "a post that was not chosen is no record"
    true
    (match ask (post installation.other_post_id) with
     | Error Shared_source.No_such_record -> true
     | Ok _ | Error (Shared_source.Unauthorized _ | Shared_source.Unavailable _) -> false);
  check
    (list string)
    "the chosen hearth"
    [ chosen_hearth ]
    (hearth_names_of (answer "the hearths" Shared_source.board_hearths));
  ignore (answer "the sub-boards" Shared_source.board_sub_boards : string);
  List.iter
    (fun (label, request) ->
       check bool label true (contains (answer label request) chosen_page))
    [ "the chosen page is listed", Shared_source.wiki_pages ~query:no_query
    ; "the chosen page", the_wiki_page
    ; "a search finds the chosen page", a_wiki_search
    ];
  List.iter
    (fun (label, request) ->
       check
         bool
         label
         true
         (contains (answer label request) installation.chosen_artifact_id))
    [ "the chosen artifact is listed", Shared_source.artifacts
    ; "the chosen artifact", the_artifact
    ];
  let attachment_digest =
    match Attachment_store.parse_id installation.chosen_attachment_id with
    | Ok sha256 -> sha256
    | Error reason -> fail reason
  in
  let attachment_through ~sha256 ~range =
    match Shared_source.attachment ~sha256 ~range with
    | Some request ->
      Shared_source.fetch_attachment source ~clock:installation.clock request
    | None -> failf "the digest %s was refused" sha256
  in
  (match attachment_through ~sha256:attachment_digest ~range:None with
   | Ok { Shared_source.part = Shared_source.Whole; bytes; _ } ->
     check string "the attachment of the chosen post" attachment_bytes bytes
   | Ok _ | Error _ -> fail "the attachment of the chosen post did not come whole");
  (match
     attachment_through
       ~sha256:attachment_digest
       ~range:(Attachment_range.of_header "bytes=0-5")
   with
   | Ok { Shared_source.part = Shared_source.Part { content_range }; bytes; _ } ->
     check string "its first six bytes" (String.sub attachment_bytes 0 6) bytes;
     check
       string
       "their range"
       (Printf.sprintf "bytes 0-5/%d" (String.length attachment_bytes))
       content_range
   | Ok _ | Error _ -> fail "the first bytes of the attachment did not come");
  check
    bool
    "an attachment that is not there is no record"
    true
    (match attachment_through ~sha256:(String.make 64 'f') ~range:None with
     | Error Shared_source.No_such_record -> true
     | Ok _ | Error (Shared_source.Unauthorized _ | Shared_source.Unavailable _) -> false);
  let before_the_rotation = copy_of_the_token "shared-reader.before-rotation" in
  (match Auth_login.mint_shared_reader ~base_path:installation.base_path with
   | Ok token_file ->
     check string "the new token is in the same file" installation.reader_token_file token_file
   | Error error -> fail (Masc_domain.masc_error_to_string error));
  refused "the token before the rotation" before_the_rotation;
  ignore (answer "with the new token, and no restart" Shared_source.board_hearths : string);
  let current = copy_of_the_token "shared-reader.current" in
  check bool "a copy of the new token reads" true (Result.is_ok (hearths_through current));
  Auth.delete_credential installation.base_path Auth_login.shared_reader_name;
  refused "the revoked token, still in its copy" current;
  refused "the token file that the revocation removed" source
;;

(* ---- the preview of the share table (RFC 3.7) ---- *)

let preview_router () = Router.create () |> Server_share_preview_http.add_routes

let preview_answer ?token () =
  dispatch ?token (preview_router ()) Server_share_preview_http.path
;;

let test_only_an_admin_reads_the_preview () =
  with_installation ~strict:true
  @@ fun installation ->
  let status ?token () = (preview_answer ?token ()).status in
  check int "no credential" 401 (status ());
  check int "a token nobody holds" 401 (status ~token:"not-a-token" ());
  check int "a Worker" 403 (status ~token:installation.worker ());
  check int "a Player" 403 (status ~token:installation.player ());
  check int "a Reader" 403 (status ~token:installation.reader ());
  let admin = preview_answer ~token:installation.admin () in
  check int "an Admin" 200 admin.status;
  check
    bool
    "the answer is not cached"
    true
    (List.mem ("cache-control", "private, no-store") admin.headers);
  check
    bool
    "and carries no CORS header"
    false
    (List.exists
       (fun (name, _) -> String.starts_with ~prefix:"access-control-" name)
       admin.headers)
;;

let test_the_preview_follows_the_file_and_says_when_a_restart_is_needed () =
  with_installation ~strict:true
  @@ fun installation ->
  let preview () =
    let answer = preview_answer ~token:installation.admin () in
    check int "an Admin is answered" 200 answer.status;
    match Share_preview.of_yojson (Yojson.Safe.from_string answer.body) with
    | Ok preview -> answer.body, preview
    | Error message -> failf "the answer is not a preview: %s" message
  in
  let hearth_counts (preview : Share_preview.t) =
    List.map
      (fun (row : Share_preview.hearth) ->
         row.name, [ row.public; row.unlisted; row.internal; row.direct; row.post_attachments ])
      preview.board_hearths
  in
  let body, first = preview () in
  check bool "the table reads" true (first.table = Share_preview.Table_read);
  check bool "no shared route has held a table yet" false first.restart_needed;
  check
    (list (pair string (list int)))
    "the chosen hearth, with the post of the fixture and its attachment"
    [ chosen_hearth, [ 1; 0; 0; 0; 1 ] ]
    (hearth_counts first);
  check
    bool
    "the wiki page is found"
    true
    (first.wiki_pages = [ chosen_page, Share_preview.Found ]);
  check
    bool
    "the artifact is found"
    true
    (first.artifacts = [ installation.chosen_artifact_id, Share_preview.Found ]);
  check bool "nothing needs attention" false (Share_preview.needs_attention first);
  check bool "the title of a post is not in the answer" false (contains body chosen_marker);
  check bool "nor the title of a post that was not chosen" false (contains body other_marker);
  (* A shared route reads the table, and the server holds it from then on. *)
  ignore
    (dispatch ~token:installation.reader installation.router "/api/v1/shared/board/hearths"
     : response);
  check bool "the table that was read is the file" false (snd (preview ())).restart_needed;
  write_runtime_toml
    ~base_path:installation.base_path
    (Printf.sprintf
       "[share]\nboard_hearths = [\"%s\", \"other\", \"typo\"]\n\
        wiki_pages = [\"%s\", \"gone-page\"]\n\
        artifacts = [\"%s\", \"artifact-ffffffffffffffffffffffffffffffff\"]\n"
       chosen_hearth
       chosen_page
       installation.chosen_artifact_id);
  let _, edited = preview () in
  check bool "the file now differs from the table the server holds" true edited.restart_needed;
  check
    (list (pair string (list int)))
    "the hearth that was added shows its post, and a hearth with no post is there with \
     nothing"
    [ chosen_hearth, [ 1; 0; 0; 0; 1 ]; "other", [ 1; 0; 0; 0; 0 ]; "typo", [ 0; 0; 0; 0; 0 ] ]
    (hearth_counts edited);
  check
    bool
    "a wiki page that is not there is missing"
    true
    (edited.wiki_pages
     = [ chosen_page, Share_preview.Found; "gone-page", Share_preview.Missing ]);
  check
    bool
    "so is an artifact"
    true
    (edited.artifacts
     = [ installation.chosen_artifact_id, Share_preview.Found
       ; "artifact-ffffffffffffffffffffffffffffffff", Share_preview.Missing
       ]);
  check bool "and that needs attention" true (Share_preview.needs_attention edited);
  check
    (list string)
    "the shared routes keep the table they hold, which does not name the added hearth"
    [ chosen_hearth ]
    (hearth_names_of
       (dispatch ~token:installation.reader installation.router "/api/v1/shared/board/hearths")
         .body);
  write_runtime_toml ~base_path:installation.base_path "[share]\nboard_hearth = [\"open\"]\n";
  let _, broken = preview () in
  check
    bool
    "a table that does not read is an answer that says so"
    true
    (match broken.table with
     | Share_preview.Table_unreadable _ -> true
     | Share_preview.Table_read -> false);
  check bool "the server still holds the table it read" true broken.restart_needed;
  check bool "nothing is listed under it" true
    (broken.board_hearths = [] && broken.wiki_pages = [] && broken.artifacts = []);
  check bool "and it needs attention" true (Share_preview.needs_attention broken)
;;

let test_the_preview_reads_nothing_when_nothing_is_chosen () =
  with_installation_sharing ~share:None ~strict:true
  @@ fun installation ->
  let answer = preview_answer ~token:installation.admin () in
  check int "an Admin is answered" 200 answer.status;
  match Share_preview.of_yojson (Yojson.Safe.from_string answer.body) with
  | Ok preview ->
    check
      bool
      "no file means an empty table, and nothing under it"
      true
      (preview.table = Share_preview.Table_read
       && preview.board_hearths = []
       && preview.wiki_pages = []
       && preview.artifacts = [])
  | Error message -> failf "the answer is not a preview: %s" message
;;

let () =
  run
    "shared-board-routes"
    [ ( "route table"
      , [ test_case
            "only the shared routes ask for CanReadShared"
            `Quick
            test_only_the_shared_routes_ask_for_can_read_shared
        ; test_case "no other route admits a Reader" `Quick test_no_other_route_admits_a_reader
        ] )
    ; ( "credentials"
      , [ test_case "who is let in, strict auth on" `Quick (test_who_is_let_in ~strict:true)
        ; test_case "who is let in, strict auth off" `Quick (test_who_is_let_in ~strict:false)
        ; test_case
            "authentication off refuses every credential"
            `Quick
            test_authentication_off_refuses_every_credential
        ; test_case
            "a revoked Reader is refused from the next request"
            `Quick
            test_a_revoked_reader_is_refused_from_the_next_request
        ; test_case "a Reader is refused at /mcp" `Quick test_a_reader_is_refused_at_mcp
        ] )
    ; ( "account server"
      , [ test_case
            "an account server reads this installation"
            `Quick
            test_the_account_server_reads_this_installation
        ] )
    ; ( "attachment"
      , [ test_case
            "the attachment route serves the stored bytes"
            `Quick
            test_the_attachment_route_serves_the_stored_bytes
        ] )
    ; ( "preview"
      , [ test_case "only an Admin reads the preview" `Quick test_only_an_admin_reads_the_preview
        ; test_case
            "the preview follows the file and says when a restart is needed"
            `Quick
            test_the_preview_follows_the_file_and_says_when_a_restart_is_needed
        ; test_case
            "the preview reads nothing when nothing is chosen"
            `Quick
            test_the_preview_reads_nothing_when_nothing_is_chosen
        ] )
    ; ( "answer"
      , [ test_case
            "the answer holds the chosen hearth only"
            `Quick
            test_the_answer_holds_the_chosen_hearth_only
        ; test_case
            "nothing is shown without a share table"
            `Quick
            test_nothing_is_shown_without_a_share_table
        ] )
    ]
;;
