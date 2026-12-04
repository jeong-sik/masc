(* Local_login against the scripted local server, and against key files of
   each shape the sign-in refuses. A key file of another user is not here:
   making one needs root. *)

open Http_test_server
module L = Masc_desktop_net.Local_login

let describe : L.failure -> string = function
  | Not_loopback -> "Not_loopback"
  | Key_missing path -> "Key_missing " ^ path
  | Key_unreadable { path = _; why } -> "Key_unreadable: " ^ why
  | Refused { status; error } -> Printf.sprintf "Refused %d %s" status (Option.value error ~default:"(no sentence)")
  | No_session -> "No_session"
  | Unreadable message -> "Unreadable " ^ message
  | No_answer _ -> "No_answer"
  | Raised message -> "Raised " ^ message

(* What a sign-in came to, as text: the session's two values, or why not. *)
let outcome = function
  | Ok (Masc_desktop_net.Http_exchange.Session { cookie; csrf }) -> Printf.sprintf "Session %s %s" cookie csrf
  | Ok (Bearer _) -> "Bearer"
  | Error failure -> describe failure

(* A workspace whose .masc/auth exists and holds no key yet. *)
let new_workspace () =
  let workspace = Filename.temp_dir "masc-desktop-login-" "" in
  let masc = Filename.concat workspace ".masc" in
  Unix.mkdir masc 0o700;
  Unix.mkdir (Filename.concat masc "auth") 0o700;
  workspace

let write path contents =
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600 path (fun channel ->
      Out_channel.output_string channel contents)

let workspace_with_key contents =
  let workspace = new_workspace () in
  write (L.key_path ~workspace) contents;
  workspace

let session_cookie = "__Host-masc_session=s-1.abc; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=604800"
let signed_in_body = {|{"csrf_token":"x-1","expires_at_ms":1,"user_id":"u-1"}|}

let answer_with_cookies ?(status = "200 OK") cookies body =
  Printf.sprintf "HTTP/1.1 %s\r\ncontent-type: application/json\r\n%scontent-length: %d\r\nconnection: close\r\n\r\n%s"
    status
    (String.concat "" (List.map (fun cookie -> "set-cookie: " ^ cookie ^ "\r\n") cookies))
    (String.length body) body

(* One sign-in against a server that answers [response] once. *)
let sign_in_against response ~workspace =
  with_server [ Close response ] @@ fun env server requests _ ->
  let result = L.sign_in env ~timeout_s:5. server.base_uri ~workspace in
  (result, server.base_uri, requests ())

let a_sign_in () =
  let workspace = workspace_with_key "\n   k-1  \nnot the key\n" in
  let result, base_uri, requests =
    sign_in_against (answer_with_cookies [ "other=1; Path=/"; session_cookie ] signed_in_body) ~workspace
  in
  Alcotest.(check string) "the session" "Session s-1.abc x-1" (outcome result);
  let port =
    match Uri.port base_uri with
    | Some port -> port
    | None -> Alcotest.fail "the test server names no port"
  in
  match requests with
  | [ request ] ->
    let header name = List.assoc_opt name request.headers in
    Alcotest.(check string) "the request" "POST /base/api/v1/auth/local-login HTTP/1.1" request.line;
    Alcotest.(check string) "the first nonblank line, trimmed" {|{"key":"k-1"}|} request.body;
    Alcotest.(check (option string)) "masc's origin"
      (Some (Printf.sprintf "http://127.0.0.1:%d" port))
      (header "origin");
    Alcotest.(check (option string)) "host with the port" (Some (Printf.sprintf "127.0.0.1:%d" port)) (header "host");
    Alcotest.(check (option string)) "JSON" (Some "application/json") (header "content-type");
    Alcotest.(check (list (option string))) "no credential of its own" [ None; None ]
      (List.map header [ "authorization"; "cookie" ])
  | requests -> Alcotest.failf "%d requests" (List.length requests)

(* An address that is not this computer's ends the sign-in before the key
   is read: the workspace does not exist, and the answer is not
   Key_missing. Nothing listens at these addresses either. *)
let not_loopback () =
  Eio_posix.run @@ fun env ->
  List.iter
    (fun address ->
      Alcotest.(check string) address "Not_loopback"
        (outcome (L.sign_in env ~timeout_s:5. (Uri.of_string address) ~workspace:"/nonexistent-masc-workspace")))
    [ "http://192.0.2.1:8935/"; "http://localhost.example:8935/"; "http://127.0.0.2:8935/"; "http://0.0.0.0:8935/" ];
  List.iter
    (fun (address, expected) -> Alcotest.(check bool) address expected (L.is_loopback (Uri.of_string address)))
    [
      ("http://127.0.0.1:8935/", true);
      ("http://localhost:8935/", true);
      ("http://LOCALHOST/", true);
      ("http://[::1]:8935/", true);
      ("https://127.0.0.1/", true);
      ("http://masc.example/", false);
    ]

(* Each key file the sign-in refuses, before any connection: nothing
   listens at the address, so a connection would answer No_answer. *)
let key_files () =
  Eio_posix.run @@ fun env ->
  let address = Uri.of_string (Printf.sprintf "http://127.0.0.1:%d/" (closed_port env)) in
  let sign_in workspace = outcome (L.sign_in env ~timeout_s:5. address ~workspace) in
  let missing = new_workspace () in
  Alcotest.(check string) "no file" ("Key_missing " ^ L.key_path ~workspace:missing) (sign_in missing);
  Alcotest.(check string) "blank" "Key_unreadable: the file is blank" (sign_in (workspace_with_key " \n\t\n"));
  let directory = new_workspace () in
  Unix.mkdir (L.key_path ~workspace:directory) 0o700;
  Alcotest.(check string) "a folder" "Key_unreadable: not a regular file" (sign_in directory);
  (* Opening a FIFO waits for a writer: this would hang. *)
  let fifo = new_workspace () in
  Unix.mkfifo (L.key_path ~workspace:fifo) 0o600;
  Alcotest.(check string) "a FIFO" "Key_unreadable: not a regular file" (sign_in fifo);
  let elsewhere = Filename.temp_file "masc-desktop-key-" "" in
  write elsewhere "k-1\n";
  let linked = new_workspace () in
  Unix.symlink elsewhere (L.key_path ~workspace:linked);
  Alcotest.(check string) "a symbolic link" "Key_unreadable: a link, not the file itself" (sign_in linked);
  let hard = new_workspace () in
  Unix.link elsewhere (L.key_path ~workspace:hard);
  Alcotest.(check string) "a second name of a file" "Key_unreadable: the file has more than one link" (sign_in hard);
  let shared = workspace_with_key "k-1\n" in
  Unix.chmod (L.key_path ~workspace:shared) 0o640;
  Alcotest.(check string) "a key readable by the group" "Key_unreadable: the key is accessible to other users"
    (sign_in shared);
  Alcotest.(check string) "larger than a key" "Key_unreadable: the file is larger than a key"
    (sign_in (workspace_with_key (String.make 5000 'k')));
  Alcotest.(check string) "a key, and nobody listening" "No_answer" (sign_in (workspace_with_key "k-1\n"))

let refusals () =
  let sign_in response =
    let result, _, _ = sign_in_against response ~workspace:(workspace_with_key "k-1\n") in
    outcome result
  in
  Alcotest.(check string) "a wrong key" "Refused 401 invalid local operator key"
    (sign_in (answer "401 Unauthorized" {|{"error":"invalid local operator key"}|}));
  Alcotest.(check string) "a refusal without a sentence" "Refused 404 (no sentence)"
    (sign_in (answer "404 Not Found" ~content_type:"text/plain" "not found"));
  Alcotest.(check string) "no cookie" "No_session" (sign_in (answer_with_cookies [] signed_in_body));
  Alcotest.(check string) "other cookies and an empty session" "No_session"
    (sign_in (answer_with_cookies [ "other=1"; "__Host-masc_session=; Path=/"; "masc_session=s-2" ] signed_in_body));
  Alcotest.(check bool) "no CSRF token" true
    (String.starts_with ~prefix:"Unreadable" (sign_in (answer_with_cookies [ session_cookie ] {|{"user_id":"u-1"}|})))

let () =
  Alcotest.run "local_login"
    [
      ( "sign-in",
        [
          Alcotest.test_case "a sign-in" `Quick a_sign_in;
          Alcotest.test_case "not loopback" `Quick not_loopback;
          Alcotest.test_case "key files" `Quick key_files;
          Alcotest.test_case "refusals" `Quick refusals;
        ] );
    ]
