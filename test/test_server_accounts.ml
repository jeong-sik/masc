(* The account server of a multi-account installation (plan S1a): what its
   table may hold, and the server itself, started on the installation that the
   entry of the boot judged, on real files in a temporary directory and a
   loopback port. Its access is published once per process, so one case
   serves, the case whose boot stops does so before the publication, and the
   executable does not link masc_test_deps, which publishes the access of a
   single user. *)

open Masc
module Read = Authz_boot_mode_read

let workspace =
  match Authz_types.Workspace_id.of_string "workspace-1" with
  | Ok id -> id
  | Error _ -> Alcotest.fail "fixture id rejected by Authz_id"
;;

let at_ms = 1_700_000_000_000

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Unix.chmod path 0o700;
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

(* ---- the table ---- *)

let answered (_ : Httpun.Request.t) reqd = Http_server_eio.Response.json_value (`Assoc []) reqd

(* One raw request through an httpun connection that dispatches on the
   table: the status of the answer. *)
let status_from_table table ~meth ~path =
  Eio_main.run (fun (_ : Eio_unix.Stdenv.base) ->
    let output = Buffer.create 256 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Server_account_table.dispatch table (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
    in
    let raw =
      Printf.sprintf "%s %s HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n" meth path
    in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    let (_ : int) =
      Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input)
    in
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
      | `Yield | `Close (_ : int) -> ()
    in
    drain ();
    match String.split_on_char ' ' (Buffer.contents output) with
    | (_ : string) :: status :: (_ : string list) -> int_of_string_opt status
    | [] | [ (_ : string) ] -> None)
;;

let refused (_ : Httpun.Request.t) reqd = Http_server_eio.Response.method_not_allowed ~allow:[] reqd

(* A router is one shared table that a registration changes in place, and the
   registration function can keep the router it was given. The table is a copy
   made from it: a route that is registered afterwards is not in it. Every
   method of its path is the 404 of a table that never held it, and a route of
   the table that it would replace answers as before. *)
let test_a_route_added_after_the_table_is_made () =
  let kept = ref None in
  let table =
    Server_account_table.make ~seen:ignore (fun router ->
      kept := Some router;
      Server_route.get Server_route.Always_public Server_health_paths.health answered router)
  in
  let late = "/late" in
  Alcotest.(check (option int))
    "a route of the table"
    (Some 200)
    (status_from_table table ~meth:"GET" ~path:Server_health_paths.health);
  (match !kept with
   | None -> Alcotest.fail "the registration was not called"
   | Some router ->
     let (_ : Http_server_eio.Router.t) =
       router
       |> Server_route.get Server_route.Always_public late answered
       |> Server_route.get Server_route.Always_public Server_health_paths.health refused
     in
     ());
  Alcotest.(check (option int))
    "a route that was registered after the table was made"
    (Some 404)
    (status_from_table table ~meth:"GET" ~path:late);
  (* A router that holds the path answers another method of it with a 405. *)
  Alcotest.(check (option int))
    "another method of its path"
    (Some 404)
    (status_from_table table ~meth:"POST" ~path:late);
  Alcotest.(check (option int))
    "the route of the table that a later one would replace"
    (Some 200)
    (status_from_table table ~meth:"GET" ~path:Server_health_paths.health)
;;

(* The record of last uses rests on this: a request the table does not tell of
   leaves a stranger's use out of the list. *)
let test_each_request_is_told_before_it_is_answered () =
  let told = ref [] in
  let table =
    Server_account_table.make
      ~seen:(fun (request : Httpun.Request.t) -> told := request.target :: !told)
      (Server_route.get
         Server_route.Always_public
         Server_health_paths.health
         (fun request reqd ->
           told := "answered" :: !told;
           answered request reqd))
  in
  let status ~meth ~path = Option.get (status_from_table table ~meth ~path) in
  let routed = status ~meth:"GET" ~path:Server_health_paths.health in
  let other_method = status ~meth:"POST" ~path:Server_health_paths.health in
  let unrouted = status ~meth:"GET" ~path:"/nothing" in
  Alcotest.(check (list int)) "the answers" [ 200; 405; 404 ] [ routed; other_method; unrouted ];
  Alcotest.(check (list string))
    "what the table told, in order"
    [ Server_health_paths.health; "answered"; Server_health_paths.health; "/nothing" ]
    (List.rev !told)
;;

(* ---- the server ---- *)

let write_file path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text);
  Unix.chmod path 0o600
;;

(* A port that was free a moment ago. *)
let free_port () =
  let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close socket)
    (fun () ->
      Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
      match Unix.getsockname socket with
      | Unix.ADDR_INET ((_ : Unix.inet_addr), port) -> port
      | Unix.ADDR_UNIX (_ : string) -> Alcotest.fail "a TCP socket has no path")
;;

let loopback =
  match Server_bootstrap_http.parse_bind_address "127.0.0.1" with
  | Ok address -> address
  | Error error -> Alcotest.fail (Server_bootstrap_http.bind_address_error_to_string error)
;;

let max_response_bytes = 1 lsl 20

(* The status line, the header lines up to the empty one, and the rest. *)
let response =
  let open Eio.Buf_read.Syntax in
  let rec header_lines lines =
    let* line = Eio.Buf_read.line in
    if String.equal line "" then Eio.Buf_read.return (List.rev lines) else header_lines (line :: lines)
  in
  let* status_line = Eio.Buf_read.line in
  let* headers = header_lines [] in
  let+ body = Eio.Buf_read.take_all in
  status_line, headers, body
;;

(* One HTTP/1.1 request on a connection of its own: the status, the header
   lines and the body. *)
let exchange ~net ~port ?host ?(headers = []) ~meth path =
  let host = Option.value host ~default:(Printf.sprintf "127.0.0.1:%d" port) in
  Eio.Switch.run (fun sw ->
    let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
    Eio.Flow.copy_string
      (Printf.sprintf
         "%s %s HTTP/1.1\r\nHost: %s\r\n%sConnection: close\r\n\r\n"
         meth
         path
         host
         (String.concat "" (List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") headers)))
      flow;
    let status_line, headers, body =
      Eio.Buf_read.parse_exn ~max_size:max_response_bytes response flow
    in
    match String.split_on_char ' ' status_line with
    | (_ : string) :: status :: (_ : string list) ->
      (match int_of_string_opt status with
       | Some status -> status, headers, body
       | None -> Alcotest.failf "no status in %S" status_line)
    | [] | [ (_ : string) ] -> Alcotest.failf "no status in %S" status_line)
;;

(* The status and the body of {!exchange}. *)
let request ~net ~port ?host ~meth path =
  let status, (_ : string list), body = exchange ~net ~port ?host ~meth path in
  status, body
;;

exception Served

let multi_account_of ~base ~config =
  match Read.boot ~base_path:base ~config_dir:(Some config) with
  | Ok (Read.Multi_account multi_account) -> multi_account
  | Ok (Read.Needs_auto_bootstrap _) -> Alcotest.fail "the boot found an unbootstrapped workspace"
  | Error (first, rest) -> Alcotest.failf "the boot refused: %s" (String.concat "; " (first :: rest))
;;

let seconds_to_serve = 30.

type installation =
  { base : string
  ; config : string
  ; store : string
  ; multi_account : Read.multi_account
  }

(* An activated installation that the entry of the boot judged. No TLS
   listener, no public identity and the default HTTP mode: the listener is
   the loopback port alone, whatever the shell of the run holds. An empty
   value is read as unset. *)
let no_login_client = {|{}|}

(* The variable of the secret that the GitHub client of a case names. The
   cases that name it set it; no case sets [unset_secret_env]. *)
let github_secret_env = "MASC_TEST_ACCOUNTS_GITHUB_SECRET"
let unset_secret_env = "MASC_TEST_ACCOUNTS_UNSET_SECRET"

let with_login_client ~member ~redirect_uri ~client_secret_env =
  Yojson.Safe.to_string
    (`Assoc
        [ ( member
          , `Assoc
              [ "client_id", `String "client-of-the-case"
              ; "redirect_uri", `String redirect_uri
              ; "client_secret_env", `String client_secret_env
              ] )
        ])
;;

let with_github_client = with_login_client ~member:"github"
let with_google_client = with_login_client ~member:"google"

let https_redirect = "https://masc.example" ^ Server_login_http.github_callback_path

let with_installation ?(auth_config = no_login_client) f =
  (* No TLS listener and no base URL, whatever the shell of the run holds: the
     names are declared file-owned as the boot load of runtime.toml declares
     them, and the values are where that load puts them. *)
  Config_boot_overrides.declare_file_owned
    [ Env_config.Transport.https_port_name; Env_config_core.http_base_url_name ];
  Config_boot_overrides.set_typed
    Env_config.Transport.https_port_name
    (Config_boot_overrides.Int 0);
  Config_boot_overrides.clear Env_config_core.http_base_url_name;
  Unix.putenv "MASC_USE_H2" "auto";
  Eio_main.run (fun env ->
    let root = Filename.temp_dir "server-accounts-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
        let base = Filename.concat root "base" in
        let config = Filename.concat root "config" in
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        Unix.mkdir base 0o700;
        (match
           Authz_bootstrap.fresh_bootstrap
             { Authz_bootstrap.base_path = base
             ; config_dir = Some config
             ; external_store = store
             ; workspace_id = workspace
             ; now_ms = (fun () -> at_ms)
             }
         with
         | Ok _ -> ()
         | Error error ->
           Alcotest.failf "bootstrap refused: %s" (Authz_bootstrap.error_to_string error));
        write_file (Auth.auth_config_file base) auth_config;
        f env { base; config; store; multi_account = multi_account_of ~base ~config }))
;;

let uncertain_label : Authz_zone.uncertain -> string = function
  | Authz_zone.Log_is_stopped _ -> "the log is stopped"
  | Authz_zone.Store_is_stopped _ -> "the store is stopped"
  | Authz_zone.Files_disagree _ -> "the files disagree"
  | Authz_zone.Store_answers_nothing -> "the store answers nothing"
;;

let mode_label : Authz_mode_state.t -> string = function
  | Authz_mode_state.Not_bootstrapped -> "not bootstrapped"
  | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) -> "multi-account"
  | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) -> "off"
;;

let open_error_label : Authz_zone.open_error -> string = function
  | Authz_zone.Store_not_opened _ -> "the store did not open"
  | Authz_zone.Log_not_opened _ -> "the log did not open"
  | Authz_zone.Not_bootstrapped { path = _ } -> "not bootstrapped"
  | Authz_zone.Log_not_checked { path = _; detail = _ } -> "the log cannot be checked"
  | Authz_zone.Store_not_there { path = _ } -> "the store is not there"
  | Authz_zone.Store_not_checked { path = _; detail = _ } -> "the store cannot be checked"
;;

let refusal_label : Server_accounts.refusal -> string = function
  | Server_accounts.Http_mode_refused _ -> "HTTP mode refused"
  | Server_accounts.Access_change_ring_refused _ -> "access change ring refused"
  | Server_accounts.Zone_not_opened error -> "zone not opened: " ^ open_error_label error
  | Server_accounts.Zone_not_trusted uncertain -> "zone not trusted: " ^ uncertain_label uncertain
  | Server_accounts.Zone_not_multi_account mode -> "zone not multi-account: " ^ mode_label mode
  | Server_accounts.Keeper_definitions_not_read { folder = _; detail = _ } ->
    "Keeper definitions not read"
  | Server_accounts.Keeper_configuration_change_left { journal = _ } ->
    "Keeper configuration change left"
  | Server_accounts.Keeper_configuration_journal_not_read { journal = _; detail = _ } ->
    "Keeper configuration journal not read"
  | Server_accounts.Login_client_refused
      (Server_account_login.Github_client_refused (Login_client.Secret_variable_unset name)) ->
    "github client refused: the variable " ^ name ^ " is not set"
  | Server_accounts.Login_client_refused
      (Server_account_login.Github_client_refused
         (Login_client.Client_refused Login_client.Redirect_uri_not_https)) ->
    "github client refused: the redirect is not https"
  | Server_accounts.Login_client_refused
      (Server_account_login.Github_client_refused
         (Login_client.Client_refused
            (Login_client.Client_id_empty | Login_client.Client_secret_empty)))
  | Server_accounts.Login_client_refused (Server_account_login.Google_client_refused _) ->
    "another login client refusal"
  | Server_accounts.Login_client_refused
      ( Server_account_login.Slack_client_refused _
      | Server_account_login.Redirect_not_the_callback { provider = Server_account_login.Slack; _ }
      | Server_account_login.Redirect_not_on_the_base_url { provider = Server_account_login.Slack; _ }
      | Server_account_login.Redirect_not_read { provider = Server_account_login.Slack; _ }
      | Server_account_login.Client_secret_file_refused { provider = Server_account_login.Slack; _ } ) ->
    "slack client refused"
  | Server_accounts.Login_client_refused
      (Server_account_login.Redirect_not_the_callback
         { provider = Server_account_login.Github; callback_path; redirect_path }) ->
    Printf.sprintf "github redirect on %s, the callback is %s" redirect_path callback_path
  | Server_accounts.Login_client_refused
      (Server_account_login.Redirect_not_the_callback
         { provider = Server_account_login.Google; callback_path; redirect_path }) ->
    Printf.sprintf "google redirect on %s, the callback is %s" redirect_path callback_path
  | Server_accounts.Login_client_refused
      (Server_account_login.Redirect_not_on_the_base_url
         { provider = Server_account_login.Github; base_url_origin; redirect_origin }) ->
    Printf.sprintf "github redirect on %s, the base URL is on %s" redirect_origin base_url_origin
  | Server_accounts.Login_client_refused
      (Server_account_login.Redirect_not_on_the_base_url
         { provider = Server_account_login.Google; base_url_origin = _; redirect_origin = _ }) ->
    "google redirect not on the base URL"
  | Server_accounts.Login_client_refused
      (Server_account_login.Redirect_not_read { provider = Server_account_login.Github; redirect_uri }) ->
    Printf.sprintf "github redirect not read: %S" redirect_uri
  | Server_accounts.Login_client_refused
      (Server_account_login.Redirect_not_read { provider = Server_account_login.Google; redirect_uri }) ->
    Printf.sprintf "google redirect not read: %S" redirect_uri
  | Server_accounts.Login_client_refused
      (Server_account_login.Client_secret_file_refused
         { provider = Server_account_login.Github; path = _; error = _ }) ->
    "github client secret file unreadable"
  | Server_accounts.Login_client_refused
      (Server_account_login.Client_secret_file_refused
         { provider = Server_account_login.Google; path = _; error = _ }) ->
    "google client secret file unreadable"
  | Server_accounts.Https_listener_refused _ -> "HTTPS listener refused"
  | Server_accounts.Listener_not_bound { host; port = _; reason = _ } ->
    "listener not bound on " ^ host
  | Server_accounts.Port_not_announced _ -> "port not announced"
  | Server_accounts.Access_not_published _ -> "access not published"
  | Server_accounts.Trust_policy_refused _ -> "trust policy refused"
;;

exception Still_serving

(* The cases below stop before the access of the process is published, so
   the case that serves can still publish it. A boot that does not stop
   serves until its switch is cancelled, so the wait for the refusal has an
   end: the exception cancels the switch and what the server forked on it. *)
(* The directory of the owner lease of an installation, beside its base. *)
let owner_dir multi_account =
  Filename.concat (Filename.dirname (Read.multi_account_base_path multi_account)) "owner"
;;

(* The account server announces its port under the BasePath lease, which the
   process of [masc start] holds when it boots one. *)
let with_lease multi_account f =
  let run_dir = owner_dir multi_account in
  if not (Sys.file_exists run_dir) then Unix.mkdir run_dir 0o700;
  match
    Server_startup_takeover.acquire_base_path_lock
      ~run_dir
      (Read.multi_account_base_path multi_account)
  with
  | Server_startup_takeover.Base_path_acquired lease ->
    Fun.protect
      ~finally:(fun () -> Server_startup_takeover.release_base_path_lease lease)
      (fun () -> f lease)
  | Server_startup_takeover.Base_path_already_owned _
  | Server_startup_takeover.Base_path_rejected _ ->
    Alcotest.fail "the lease of the installation was not acquired"
;;

let boot_outcome_under lease env ~port multi_account =
  match
    Eio.Switch.run (fun sw ->
      Eio.Fiber.first
        (fun () ->
          match
            Server_accounts.run
              ~sw
              ~env
              ~address:loopback
              ~port
              ~lease
              ~start_engine:(fun (_ : Runtime_account_access.published) ->
                Alcotest.fail "a boot that stops started the engine")
              multi_account
          with
          | Ok () -> "returned"
          | Error refusal -> refusal_label refusal)
        (fun () ->
          Eio.Time.sleep (Eio.Stdenv.clock env) seconds_to_serve;
          raise Still_serving))
  with
  | outcome -> outcome
  | exception Still_serving -> "still serving"
;;

let boot_outcome env ~port multi_account =
  with_lease multi_account @@ fun lease -> boot_outcome_under lease env ~port multi_account
;;

(* The judgment read a store that matched the log. A store that is gone when
   the zone opens is not opened, and nothing is made where it was: a volume
   that is mounted again finds its mount point as it left it. *)
let test_stops_when_the_store_is_gone () =
  with_installation (fun env { base = _; config = _; store; multi_account } ->
    let directory = Filename.dirname store in
    remove_tree directory;
    Alcotest.(check string)
      "the boot over a store that is gone"
      "zone not opened: the store is not there"
      (boot_outcome env ~port:(free_port ()) multi_account);
    Alcotest.(check bool) "no directory is made for the store" false (Sys.file_exists directory))
;;

(* A store that holds no line when the zone opens is the store of row 8: the
   zone opens, cannot be trusted, and the boot stops as that row stops. *)
let test_stops_when_the_store_was_emptied () =
  with_installation (fun env { base = _; config = _; store; multi_account } ->
    Out_channel.with_open_gen
      [ Open_wronly; Open_trunc; Open_binary ]
      0o600
      store
      (fun (_ : Out_channel.t) -> ());
    Alcotest.(check string)
      "the boot over a store that was emptied"
      "zone not trusted: the store answers nothing"
      (boot_outcome env ~port:(free_port ()) multi_account))
;;

(* The judgment read a log in Multi_account. An Off that is written before
   the zone opens leaves a zone that can be trusted and that serves no
   account. *)
let test_stops_when_the_accounts_were_turned_off () =
  with_installation (fun env { base; config = _; store; multi_account } ->
    let zone =
      match
        Authz_zone.open_at_start ~changes:None
          ~now_ms:(fun () -> at_ms + 1)
          ~log_path:(Authz_log.path_of_base_path ~base_path:base)
          ~store_path:store
      with
      | Ok zone -> zone
      | Error error -> Alcotest.failf "zone not opened: %s" (Authz_zone.open_error_to_string error)
    in
    let workspace_id =
      match ((Authz_zone.snapshot zone).Authz_zone.state).Authz_state.mode with
      | Authz_mode_state.Multi_account id -> id
      | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off _ ->
        Alcotest.fail "expected Multi_account zone"
    in
    let body =
      match Authz_mode_event.to_body { Authz_mode_event.event = Authz_mode_event.Off; workspace_id } with
      | Ok body -> body
      | Error err -> Alcotest.failf "off body: %s" (Authz_body.error_to_string err)
    in
    (match
       Authz_zone.commit
         zone
         { Authz_zone.author = Authz_records.Author.Local_operator
         ; kind = Authz_record.Kind.Mode_event
         ; body
         }
     with
     | Ok (_ : Authz_zone.committed) -> ()
     | Error error -> Alcotest.failf "the Off commit failed: %s" (Authz_zone.error_detail error));
    Alcotest.(check string)
      "the boot over a log that was turned off"
      "zone not multi-account: off"
      (boot_outcome env ~port:(free_port ()) multi_account))
;;

(* The folder the engine reads definitions from holds one the authorization
   log names as a Person Keeper, one it names as an Operator Keeper, and one
   it does not name. The boot lists the folder but does not judge the names
   in it, so none of them stops it; the case keeps that stop from coming back.
   The base URL is on another origin than the redirect of the login client, so
   the boot stops there, a step after the Keeper checks and before the engine
   starts. *)
let test_keeper_definitions_do_not_stop_the_boot () =
  Unix.putenv github_secret_env "secret-of-the-case";
  with_installation
    ~auth_config:
      (with_github_client ~redirect_uri:https_redirect ~client_secret_env:github_secret_env)
    (fun env { base; config = _; store; multi_account } ->
    let ok_exn = function
      | Ok v -> v
      | Error _ -> Alcotest.fail "fixture authz value refused"
    in
    let zone =
      match
        Authz_zone.open_at_start ~changes:None
          ~now_ms:(fun () -> at_ms + 1)
          ~log_path:(Authz_log.path_of_base_path ~base_path:base)
          ~store_path:store
      with
      | Ok z -> z
      | Error e -> Alcotest.fail (Authz_zone.open_error_to_string e)
    in
    let user_id = ok_exn (Authz_types.User_id.of_string (String.make 32 'a')) in
    let invite_id = ok_exn (Authz_types.Invite_id.of_string "invite-alice") in
    let namespace = ok_exn (Authz_types.Account_home_namespace.of_string "ns-alice") in
    let commit ~author ~kind body =
      match Authz_zone.commit zone { Authz_zone.author; kind; body } with
      | Ok (_ : Authz_zone.committed) -> ()
      | Error e -> Alcotest.fail (Authz_zone.error_detail e)
    in
    commit
      ~author:Authz_records.Author.Local_operator
      ~kind:Authz_record.Kind.Invite
      (ok_exn
         (Authz_invite_event.to_body
            (Authz_invite_event.Issued
               { invite_id
               ; token_digest = Authz_invite_event.Token_digest.of_token "token-alice"
               ; expires_at_ms = at_ms + 3_600_000
               ; role = Authz_invite_event.Admin
               })));
    commit
      ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human user_id))
      ~kind:Authz_record.Kind.Admission
      (ok_exn
         (Authz_admission_event.to_body
            { Authz_admission_event.user_id
            ; identity = ok_exn (Authz_external_identity.google ~sub:"alice")
            ; through = Authz_admission_event.Invite invite_id
            ; membership = { workspace_id = workspace; account_home_namespace = namespace }
            }));
    let keeper_id = ok_exn (Authz_types.Keeper_id.of_string "keeper-alice") in
    let turn_scope =
      { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
      ; channels =
          Authz_types.Channel_scope.only
            (Authz_types.Channel.Set.of_list Authz_types.Channel.[ Autonomous; Direct ])
      ; allowed_effects = Authz_types.Effect_scope.all
      }
    in
    (match
       Authz_keeper.make
         zone
         ~user_id
         ~keeper_id
         ~turn_scope
         ~draw:(fun () -> "policy-alice")
         ~draw_engine_name:(fun () -> "kp-alice")
     with
     | Ok () -> ()
     | Error e -> Alcotest.fail (Authz_keeper.error_detail e));
    let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    write_file
      (Filename.concat folder "kp-alice.toml")
      "[keeper]\ninstructions = \"Review the work.\"\n";
    let name = ok_exn (Authz_types.Engine_name.of_string "kp-alice") in
    (match Server_accounts.register_operator_keepers ~base_path:base ~zone [ name ] with
     | Error (Server_accounts.Name_owned_by_person refused) ->
       Alcotest.(check string)
         "an existing person Keeper cannot be registered by the operator"
         "kp-alice"
         (Authz_types.Engine_name.to_string refused)
     | Error error -> Alcotest.fail (Server_accounts.operator_registration_error_to_string error)
     | Ok _ -> Alcotest.fail "registered an existing person Keeper as operator");
    let op_name = ok_exn (Authz_types.Engine_name.of_string "op-fleet") in
    write_file
      (Filename.concat folder "op-fleet.toml")
      "[keeper]\ninstructions = \"Run operator work.\"\n";
    (match Authz_keeper.register_operator zone ~author:Authz_records.Author.Local_operator op_name with
     | Ok () -> ()
     | Error e -> Alcotest.fail (Authz_keeper.error_detail e));
    write_file (Filename.concat folder "stray.toml") "[keeper]\n";
    Config_boot_overrides.set Env_config_core.http_base_url_name "https://other.example";
    Alcotest.(check string)
      "named Person and Operator definitions and an unnamed one pass the Keeper checks"
      "github redirect on https://masc.example, the base URL is on https://other.example"
      (boot_outcome env ~port:(free_port ()) multi_account))
;;

(* A folder of definitions in a state the boot cannot read stops it, where
   the engine would read it as holding no definition. The folder is a
   symbolic link to itself, which cannot be stat-ed (ELOOP) whoever runs the
   case. *)
let test_stops_when_the_folder_of_definitions_cannot_be_read () =
  with_installation (fun env { base; config = _; store = _; multi_account } ->
    let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    Fs_compat.mkdir_p (Filename.dirname folder);
    Unix.symlink (Filename.basename folder) folder;
    Alcotest.(check string)
      "the boot over a folder of definitions in an unknown state"
      "Keeper definitions not read"
      (boot_outcome env ~port:(free_port ()) multi_account))
;;

(* A journal of a change of a Keeper configuration that did not finish stops
   the boot, with no definition in the folder: the first step of the engine
   would roll the change back by writing the definition the journal records.
   The journal is the one the engine resolves for the base. *)
let test_stops_on_a_keeper_configuration_journal () =
  with_installation (fun env { base; config = _; store = _; multi_account } ->
    let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    let change =
      { Keeper_config_journal.tx_id = "made-up-change"
      ; keeper_name = "made-up"
      ; manifest_before = Keeper_config_journal.Manifest_bytes "[keeper]\n"
      ; runtime_before = None
      ; manifest_path = Filename.concat folder "made-up.toml"
      ; runtime_path = None
      ; started_at_unix = 0.0
      ; phase = Keeper_config_journal.Prepared
      }
    in
    write_file
      (Keeper_config_journal.journal_path_for_base_path ~base_path:base)
      (Yojson.Safe.to_string (Keeper_config_journal.record_to_yojson change));
    Alcotest.(check string)
      "the boot over a journal of a Keeper configuration change"
      "Keeper configuration change left"
      (boot_outcome env ~port:(free_port ()) multi_account))
;;

let test_operator_keeper_migration_preflight () =
  with_installation (fun _env { base; config = _; store = _; multi_account = _ } ->
    let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    let definition name = Filename.concat folder (name ^ ".toml") in
    let preflight () = Server_accounts.preflight_operator_keepers ~base_path:base in
    write_file folder "a file at the Keepers directory path";
    (match preflight () with
     | Error (Server_accounts.Boot_check_refused (Server_accounts.Keeper_definitions_not_read _)) -> ()
     | Error _ | Ok _ -> Alcotest.fail "a non-directory Keepers path must prevent preflight");
    Unix.unlink folder;
    write_file (definition "fleet-b") "[keeper]\ninstructions = \"Review the work.\"\n";
    write_file
      (definition "fleet-a")
      "[keeper]\nname = \"fleet-a\"\ninstructions = \"Review the work.\"\n";
    (match preflight () with
     | Error error -> Alcotest.fail (Server_accounts.keeper_migration_refusal_to_string error)
     | Ok names ->
       Alcotest.(check (list string))
         "the existing definitions are listed in a stable order"
         [ "fleet-a"; "fleet-b" ]
         (List.map Authz_types.Engine_name.to_string names));
    (match
       Masc.Person_keeper_declaration.make
         ~keeper_id:(Result.get_ok (Authz_types.Keeper_id.of_string "notes"))
         { Masc.Person_keeper_declaration.activation_mode = None; instructions = None }
     with
     | Error reason -> Alcotest.fail reason
     | Ok theirs ->
       write_file (definition "kp-1") (Masc.Person_keeper_declaration.content theirs));
    (match preflight () with
     | Error error -> Alcotest.fail (Server_accounts.keeper_migration_refusal_to_string error)
     | Ok names ->
       Alcotest.(check (list string))
         "a person's definition is not the operator's to register"
         [ "fleet-a"; "fleet-b" ]
         (List.map Authz_types.Engine_name.to_string names));
    let invalid_definition = definition "fleet-c" in
    List.iter
      (fun (label, contents) ->
         write_file invalid_definition contents;
         match preflight () with
         | Error (Server_accounts.Invalid_definition { path; detail = _ }) ->
           Alcotest.(check string) label invalid_definition path
         | Error (Server_accounts.Boot_check_refused _) | Ok _ ->
           Alcotest.fail (label ^ " was not refused"))
      [ ( "a mismatched name"
        , "[keeper]\nname = \"fleet-b\"\ninstructions = \"Review the work.\"\n" )
      ; "missing instructions", "[keeper]\n"
      ; "whitespace instructions", "[keeper]\ninstructions = \"   \"\n"
      ; "placeholder instructions", "[keeper]\ninstructions = \"OPERATOR_TODO\"\n"
      ];
    let journal = Keeper_config_journal.journal_path_for_base_path ~base_path:base in
    write_file journal "unfinished";
    match preflight () with
    | Error (Server_accounts.Boot_check_refused (Server_accounts.Keeper_configuration_change_left _)) -> ()
    | Error _ | Ok _ -> Alcotest.fail "a pending config change must prevent preflight")
;;

let test_operator_keeper_registration () =
  with_installation (fun _env { base; config = _; store; multi_account = _ } ->
    let open_zone () =
      match
        Authz_zone.open_at_start ~changes:None
          ~now_ms:(fun () -> at_ms + 1)
          ~log_path:(Authz_log.path_of_base_path ~base_path:base)
          ~store_path:store
      with
      | Ok zone -> zone
      | Error error -> Alcotest.fail (Authz_zone.open_error_to_string error)
    in
    let engine_name raw =
      match Authz_types.Engine_name.of_string raw with
      | Ok name -> name
      | Error error -> Alcotest.fail (Authz_id.error_to_string error)
    in
    let owner zone raw =
      match Authz_zone.read zone with
      | Error error -> Alcotest.fail (Authz_zone.uncertain_detail error)
      | Ok trusted ->
        let state = (trusted :> Authz_zone.snapshot).state in
        Authz_keeper_state.engine_owner state.Authz_state.keepers raw
    in
    let zone = open_zone () in
    let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    let existing = engine_name "fleet-a" in
    let missing = engine_name "fleet-missing" in
    let definition = Filename.concat folder "fleet-a.toml" in
    write_file definition "[keeper]\n";
    (match Server_accounts.register_operator_keepers ~base_path:base ~zone [ existing ] with
     | Error (Server_accounts.Migration_preflight_refused (Server_accounts.Invalid_definition _)) -> ()
     | Error error -> Alcotest.fail (Server_accounts.operator_registration_error_to_string error)
     | Ok _ -> Alcotest.fail "an unmaterializable Keeper was registered");
    Alcotest.(check bool) "an invalid definition reserves no name" true
      (Option.is_none (owner zone "fleet-a"));
    write_file definition "[keeper]\ninstructions = \"Review the work.\"\n";
    (match Server_accounts.register_operator_keepers ~base_path:base ~zone [ existing; missing ] with
     | Error (Server_accounts.Definition_not_found _) -> ()
     | Error error -> Alcotest.fail (Server_accounts.operator_registration_error_to_string error)
     | Ok _ -> Alcotest.fail "registration with an undefined Keeper was not refused");
    Alcotest.(check bool) "a refused selection appends no earlier name" true
      (Option.is_none (owner zone "fleet-a"));
    (match Server_accounts.register_operator_keepers ~base_path:base ~zone [ existing; existing ] with
     | Ok [ Server_accounts.Registered _ ] -> ()
     | Error error -> Alcotest.fail (Server_accounts.operator_registration_error_to_string error)
     | Ok _ -> Alcotest.fail "a duplicated selection did not write exactly one record");
    let reopened = open_zone () in
    Alcotest.(check bool) "operator ownership survives reopening the zone" true
      (owner reopened "fleet-a" = Some Authz_keeper_state.Operator);
    match Server_accounts.register_operator_keepers ~base_path:base ~zone:reopened [ existing ] with
    | Ok [ Server_accounts.Already_registered _ ] -> ()
    | Error error -> Alcotest.fail (Server_accounts.operator_registration_error_to_string error)
    | Ok _ -> Alcotest.fail "retry was not recognised as already registered")
;;

let recorded_port ~base =
  match Workspace_connection.read ~base_path:base with
  | Ok recorded -> Option.map Workspace_connection.to_int recorded
  | Error error -> Alcotest.fail (Workspace_connection.error_message error)
;;

(* The HTTP mode of the process is read once and kept
   ([Env_config.Transport.configure_h2_from_env]); a value outside its
   vocabulary is refused and not kept. This case therefore runs before every
   case that reads the mode: after one of them the value below is not read. *)
(* A login client that config.json names and that cannot be built stops the
   boot: the server does not come up with the login of that provider left
   out. The port is not bound yet, so nothing is recorded for the CLI. *)
let test_stops_when_a_login_client_is_refused () =
  Unix.putenv github_secret_env "secret-of-the-case";
  List.iter
    (fun (auth_config, expected) ->
      with_installation ~auth_config (fun env { base; config = _; store = _; multi_account } ->
        Alcotest.(check string)
          "the boot over a login client that is refused"
          expected
          (boot_outcome env ~port:(free_port ()) multi_account);
        Alcotest.(check (option int)) "no port is recorded for the CLI" None (recorded_port ~base)))
    [ ( with_github_client ~redirect_uri:https_redirect ~client_secret_env:unset_secret_env
      , "github client refused: the variable " ^ unset_secret_env ^ " is not set" )
    ; ( with_github_client
          ~redirect_uri:("http://masc.example" ^ Server_login_http.github_callback_path)
          ~client_secret_env:github_secret_env
      , "github client refused: the redirect is not https" )
    ; ( with_github_client
          ~redirect_uri:"https://masc.example/auth/oidc/callback"
          ~client_secret_env:github_secret_env
      , "github redirect on /auth/oidc/callback, the callback is /auth/github/callback" )
    ; ( with_github_client ~redirect_uri:"https://masc.example" ~client_secret_env:github_secret_env
      , "github redirect on , the callback is /auth/github/callback" )
    ; ( with_github_client
          ~redirect_uri:(https_redirect ^ "/")
          ~client_secret_env:github_secret_env
      , "github redirect on /auth/github/callback/, the callback is /auth/github/callback" )
      (* The provider is sent the redirect as it is written and the router
         finds a route by the bytes of a path, so a path that only decodes
         or resolves to the callback is one this server answers 404 on
         ([test_serves_its_table_alone]). *)
    ; ( with_github_client
          ~redirect_uri:"https://masc.example/%61uth/github/callback"
          ~client_secret_env:github_secret_env
      , "github redirect on /%61uth/github/callback, the callback is /auth/github/callback" )
    ; ( with_github_client
          ~redirect_uri:"https://masc.example/auth%2Fgithub/callback"
          ~client_secret_env:github_secret_env
      , "github redirect on /auth%2Fgithub/callback, the callback is /auth/github/callback" )
    ; ( with_github_client
          ~redirect_uri:"https://masc.example/auth/../auth/github/callback"
          ~client_secret_env:github_secret_env
      , "github redirect on /auth/../auth/github/callback, the callback is /auth/github/callback"
      )
    ; ( with_google_client
          ~redirect_uri:"https://masc.example/auth/oidc/%63allback"
          ~client_secret_env:github_secret_env
      , "google redirect on /auth/oidc/%63allback, the callback is /auth/oidc/callback" )
    ; ( with_google_client
          ~redirect_uri:"https://masc.example/auth/oidc%2Fcallback"
          ~client_secret_env:github_secret_env
      , "google redirect on /auth/oidc%2Fcallback, the callback is /auth/oidc/callback" )
    ; ( with_google_client
          ~redirect_uri:"https://masc.example/auth/./oidc/callback"
          ~client_secret_env:github_secret_env
      , "google redirect on /auth/./oidc/callback, the callback is /auth/oidc/callback" )
    ]
;;

(* The operator told the server its public address. A login client whose
   redirect is on another origin would send every login to another server.
   With no base URL the server knows no public address and compares nothing
   ([test_serves_its_table_alone] boots that way). *)
let redirect_check_label = function
  | Ok Server_account_login.Compared_with_the_base_url -> "compared"
  | Ok Server_account_login.No_base_url -> "no base URL"
  | Error refusal -> refusal_label (Server_accounts.Login_client_refused refusal)
;;

let base_url_of text = Result.get_ok (Public_base_url.parse text)

let test_keeper_slack_login_clients () =
  let module Login = Server_account_login in
  let callback = Slack_link_routes.callback_path in
  let origin = "https://masc.example" in
  let base_url =
    match Server_request_authority.make_trust_policy ~bind_host:"127.0.0.1" ~bind_port:8935
            ~https_port:None ~explicit_base_url:(Some (base_url_of origin)) with
    | Ok policy -> Some (Server_request_authority.projection_context policy)
    | Error error -> Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
  in
  let app ?(redirect_uri = origin ^ callback) ?(env = "APP_LOGIN") client_id =
    { Masc_domain.client_id; redirect_uri; client_secret = Masc_domain.Client_secret_env env }
  in
  let getenv name = if String.equal name "APP_LOGIN" then Some "login-fixture" else None in
  let load ?slack second =
    Login.clients_of_config ~getenv
      { Read.google = None; github = None; slack
      ; slack_apps = [ "A1", app "first"; "A2", second ] }
  in
  let loaded = function
    | Error error -> Alcotest.fail (Login.refusal_to_string error)
    | Ok clients -> clients
  in
  let clients = loaded (load (app "second")) in
  let { Slack_link_routes.clients = configured; cache = _ } = Option.get clients.slack in
  Alcotest.(check bool) "no shared client needed" true (Option.is_none configured.shared);
  Alcotest.(check (list (pair string string))) "both app registrations"
    [ "A1", "first"; "A2", "second" ]
    (List.map (fun (id, client) -> id, Login_client.client_id client) configured.apps);
  Alcotest.(check bool) "registered origin" true
    (Result.is_ok (Login.redirects_on_the_server ~base_url clients));
  let slack = app "shared" in
  Alcotest.(check bool) "an invalid app cannot fall back to the shared client" true
    (Result.is_error (load ~slack (app "second" ~env:"ABSENT")));
  Alcotest.(check bool) "each app must name the link callback" true
    (Result.is_error (load ~slack (app "second" ~redirect_uri:(origin ^ "/auth/elsewhere"))));
  let other = app "second" ~redirect_uri:("https://elsewhere.example" ^ callback) in
  Alcotest.(check bool) "each app must use the server origin" true
    (Result.is_error (Login.redirects_on_the_server ~base_url (loaded (load ~slack other))))
;;

(* A redirect is read as the operator wrote it: an origin and a path. The
   origin is the same one in another case of its scheme or its host and with
   the default port written out; the path is the callback byte for byte.
   What is not an https URL of a host is refused by the client itself. *)
let test_reads_a_redirect_as_it_is_written () =
  let base_url =
    match
      Server_request_authority.make_trust_policy
        ~bind_host:"127.0.0.1"
        ~bind_port:8935
        ~https_port:None
        ~explicit_base_url:(Some (base_url_of "https://masc.example"))
    with
    | Ok policy -> Some (Server_request_authority.projection_context policy)
    | Error error -> Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
  in
  let outcome_of login_clients =
    match
      Server_account_login.clients_of_config
        ~getenv:(fun (_ : string) -> Some "secret-of-the-case")
        login_clients
    with
    | Ok clients ->
      redirect_check_label (Server_account_login.redirects_on_the_server ~base_url clients)
    | Error refusal -> refusal_label (Server_accounts.Login_client_refused refusal)
  in
  let member redirect_uri =
    Some
      { Masc_domain.client_id = "client-of-the-case"
      ; redirect_uri
      ; client_secret = Masc_domain.Client_secret_env github_secret_env
      }
  in
  let github = Server_login_http.github_callback_path in
  let google = Server_login_http.google_callback_path in
  List.iter
    (fun (redirect_uri, expected) ->
      Alcotest.(check string)
        (Printf.sprintf "the GitHub redirect %S" redirect_uri)
        expected
        (outcome_of { Read.google = None; github = member redirect_uri; slack = None; slack_apps = [] }))
    [ "https://masc.example" ^ github, "compared"
    ; "HTTPS://MASC.Example" ^ github, "compared"
    ; "https://masc.example:443" ^ github, "compared"
    ; ( "https://masc.example:8443" ^ github
      , "github redirect on https://masc.example:8443, the base URL is on https://masc.example" )
    ; ( "https://masc.ex%61mple" ^ github
      , "github redirect on https://masc.ex%61mple, the base URL is on https://masc.example" )
    ; ( "https://masc.example:" ^ github
      , Printf.sprintf "github redirect not read: %S" ("https://masc.example:" ^ github) )
    ; ( "https://masc.example:99999999999999999999" ^ github
      , Printf.sprintf
          "github redirect not read: %S"
          ("https://masc.example:99999999999999999999" ^ github) )
    ; ( "https://person@masc.example" ^ github
      , Printf.sprintf "github redirect not read: %S" ("https://person@masc.example" ^ github) )
    ; "https://masc.example:0" ^ github, "github client refused: the redirect is not https"
    ; ( "https://masc.example:65536" ^ github
      , Printf.sprintf "github redirect not read: %S" ("https://masc.example:65536" ^ github) )
    ; "http://masc.example" ^ github, "github client refused: the redirect is not https"
    ; "ftp://masc.example" ^ github, "github client refused: the redirect is not https"
    ; ( "https://masc.example/%61uth/github/callback"
      , "github redirect on /%61uth/github/callback, the callback is " ^ github )
    ; ( "https://masc.example/auth/%2e%2e/auth/github/callback"
      , "github redirect on /auth/%2e%2e/auth/github/callback, the callback is " ^ github )
    ; ( "https://masc.example/auth/github/c%41llback"
      , "github redirect on /auth/github/c%41llback, the callback is " ^ github )
    ; ( "https://masc.example/Auth/github/callback"
      , "github redirect on /Auth/github/callback, the callback is " ^ github )
    ; ( "https://masc.example/" ^ github
      , "github redirect on /" ^ github ^ ", the callback is " ^ github )
    ; ( "https://masc.example" ^ github ^ "\n"
      , "github client refused: the redirect is not https" )
    ; "https://masc.example" ^ github ^ "?", "github client refused: the redirect is not https"
    ; "https://masc.example" ^ github ^ "#", "github client refused: the redirect is not https"
    ];
  List.iter
    (fun (redirect_uri, expected) ->
      Alcotest.(check string)
        (Printf.sprintf "the Google redirect %S" redirect_uri)
        expected
        (outcome_of { Read.google = member redirect_uri; github = None; slack = None; slack_apps = [] }))
    [ "https://masc.example" ^ google, "compared"
    ; "https://Masc.Example:443" ^ google, "compared"
    ; ( "https://masc.example/auth/oidc/%63allback"
      , "google redirect on /auth/oidc/%63allback, the callback is " ^ google )
    ; ( "https://masc.example:" ^ google
      , Printf.sprintf "google redirect not read: %S" ("https://masc.example:" ^ google) )
    ]
;;

let test_compares_a_redirect_with_the_base_url () =
  let clients =
    match
      Server_account_login.clients_of_config
        ~getenv:(fun (_ : string) -> Some "secret-of-the-case")
        { Read.google = None
        ; github =
            Some
              { Masc_domain.client_id = "client-of-the-case"
              ; redirect_uri = https_redirect
              ; client_secret = Masc_domain.Client_secret_env github_secret_env
              }
        ; slack = None
        ; slack_apps = []
        }
    with
    | Ok clients -> clients
    | Error refusal -> Alcotest.fail (Server_account_login.refusal_to_string refusal)
  in
  List.iter
    (fun (explicit_base_url, expected) ->
      let base_url =
        Option.map
          (fun (_ : string) ->
            match
              Server_request_authority.make_trust_policy
                ~bind_host:"127.0.0.1"
                ~bind_port:8935
                ~https_port:None
                ~explicit_base_url:(Option.map base_url_of explicit_base_url)
            with
            | Ok policy -> Server_request_authority.projection_context policy
            | Error error ->
              Alcotest.fail (Server_request_authority.trust_policy_error_to_string error))
          explicit_base_url
      in
      Alcotest.(check string)
        ("under the base URL " ^ Option.value explicit_base_url ~default:"(none)")
        expected
        (redirect_check_label (Server_account_login.redirects_on_the_server ~base_url clients)))
    [ None, "no base URL"
    ; Some "https://masc.example", "compared"
    ; Some "https://masc.example:443", "compared"
    ; Some "https://MASC.example", "compared"
    ; ( Some "https://other.example"
      , "github redirect on https://masc.example, the base URL is on https://other.example" )
    ; ( Some "https://masc.example:8443"
      , "github redirect on https://masc.example, the base URL is on https://masc.example:8443" )
    ; ( Some "http://masc.example"
      , "github redirect on https://masc.example, the base URL is on http://masc.example" )
    ]
;;

(* transport.http_base_url as the load of runtime.toml leaves it in the boot
   store ([None]: absent). A case that has not loaded runtime.toml still reads
   a variable of the slot's name, so the variable is absent while [f] runs.
   Both go back afterwards. *)
let with_base_url value f =
  let name = Env_config_core.http_base_url_name in
  let inherited = Sys.getenv_opt name in
  Unix.unsetenv name;
  Fun.protect ~finally:(fun () -> Option.iter (Unix.putenv name) inherited) @@ fun () ->
  let previous = Config_boot_overrides.get_typed_opt name in
  let install = function
    | Some typed -> Config_boot_overrides.set_typed name typed
    | None -> Config_boot_overrides.clear name
  in
  install (Option.map (fun url -> Config_boot_overrides.String url) value);
  Fun.protect ~finally:(fun () -> install previous) f

(* An Excel editor at [address], as a saved runtime.toml and the environment
   name it, while [f] runs. *)
let with_excel_editor address f =
  let module Setting = Office_editor_setting in
  let saved =
    [ Setting.store_name Setting.Editor, address
    ; Setting.store_name Setting.Masc_for_the_editor, "http://host.docker.internal:8935"
    ]
  in
  let previous = List.map (fun (name, _) -> name, Config_boot_overrides.get_typed_opt name) saved in
  let secret = Sys.getenv_opt Setting.secret_name in
  List.iter (fun (name, value) -> Config_boot_overrides.set name value) saved;
  Unix.putenv Setting.secret_name (String.make 32 's');
  Fun.protect f ~finally:(fun () ->
    List.iter
      (function
        | name, Some value -> Config_boot_overrides.set_typed name value
        | name, None -> Config_boot_overrides.clear name)
      previous;
    match secret with
    | Some value -> Unix.putenv Setting.secret_name value
    | None -> Unix.unsetenv Setting.secret_name)

(* A shell variable of the slot's name ([None]: absent), which no reader of the
   base URL consults. What the shell had goes back afterwards. *)
let with_shell_base_url value f =
  let name = Env_config_core.http_base_url_name in
  let inherited = Sys.getenv_opt name in
  let install = function
    | Some value -> Unix.putenv name value
    | None -> Unix.unsetenv name
  in
  install value;
  Fun.protect ~finally:(fun () -> install inherited) f
;;

(* runtime.toml of the base path names the base URL (transport.http_base_url,
   which the loader leaves in the boot store), and the shell exports a variable
   of the slot's name: the boot compares the redirect with the address of the
   file before it announces its port. The variable is not read. *)
let test_compares_a_redirect_with_the_base_url_of_the_file () =
  Unix.putenv github_secret_env "secret-of-the-case";
  with_installation
    ~auth_config:
      (with_github_client ~redirect_uri:https_redirect ~client_secret_env:github_secret_env)
    (fun env { base; config = _; store = _; multi_account } ->
      with_shell_base_url (Some "https://shell.example") @@ fun () ->
      with_base_url (Some "https://other.example") @@ fun () ->
      Alcotest.(check string)
        "the boot under the base URL of the file"
        "github redirect on https://masc.example, the base URL is on https://other.example"
        (boot_outcome env ~port:(free_port ()) multi_account);
      Alcotest.(check (option int)) "no port is recorded for the CLI" None (recorded_port ~base))
;;

(* With no base URL in the file, the listener supplies none: the address it
   bound reaches readers as MASC_HOST and the port, not as a base URL. *)
let test_the_listener_writes_no_base_url () =
  with_shell_base_url None @@ fun () ->
  with_base_url None @@ fun () ->
  let _http_config = Server_bootstrap_http.make_http_config ~address:loopback ~port:8935 in
  Alcotest.(check (option string))
    "no variable of the slot's name is written"
    None
    (Sys.getenv_opt Env_config_core.http_base_url_name);
  Alcotest.(check (option string))
    "the getter sees no base URL"
    None
    (Option.map
       (fun (base : Public_base_url.t) -> base.text)
       (Env_config_core.masc_http_base_url_opt ()))
;;

let test_stops_on_an_http_mode_outside_its_vocabulary () =
  with_installation (fun env { base; config = _; store; multi_account } ->
    (* The store is gone too: a boot that opened the zone before it read the
       mode would stop on the store. *)
    remove_tree (Filename.dirname store);
    Unix.putenv "MASC_USE_H2" "sometimes";
    Alcotest.(check string)
      "the boot under an HTTP mode outside its vocabulary"
      "HTTP mode refused"
      (boot_outcome env ~port:(free_port ()) multi_account);
    Alcotest.(check (option int)) "no port is recorded" None (recorded_port ~base))
;;

(* A port that another socket listens on. *)
let test_stops_when_the_port_is_taken () =
  with_installation (fun env { base; config = _; store = _; multi_account } ->
    let taken = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
    Fun.protect
      ~finally:(fun () -> Unix.close taken)
      (fun () ->
        Unix.bind taken (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
        Unix.listen taken 1;
        let port =
          match Unix.getsockname taken with
          | Unix.ADDR_INET ((_ : Unix.inet_addr), port) -> port
          | Unix.ADDR_UNIX (_ : string) -> Alcotest.fail "a TCP socket has no path"
        in
        Alcotest.(check string)
          "the boot on a port that is taken"
          "listener not bound on 127.0.0.1"
          (boot_outcome env ~port multi_account);
        (* A boot that stopped leaves no port for the CLI of the workspace. *)
        Alcotest.(check (option int)) "no port is recorded" None (recorded_port ~base)))
;;

(* The file the announcement lock is taken on is a directory, so the port
   that bound cannot be announced. The boot stops before the access of the
   process is published. *)
let test_stops_when_the_port_cannot_be_announced () =
  with_installation (fun env { base; config = _; store = _; multi_account } ->
    let run_dir = owner_dir multi_account in
    Unix.mkdir run_dir 0o700;
    Unix.mkdir
      (Server_startup_takeover.For_testing.lease_path
         ~run_dir:(Unix.realpath run_dir)
         ~canonical_base_path:(Unix.realpath base)
       ^ ".account-server")
      0o700;
    Alcotest.(check string)
      "the boot whose port cannot be announced"
      "port not announced"
      (boot_outcome env ~port:(free_port ()) multi_account);
    Alcotest.(check (option int)) "no port is recorded" None (recorded_port ~base))
;;

(* The redirect of the login client is compared with the base URL after the
   port bound. The boot stops before it announces: a command that reads the
   announcement reads a server that goes on to serve. The kernel is asked
   while the lease is still held, because the release of the lease withdraws
   an announcement. *)
let test_stops_before_it_announces_when_a_redirect_is_refused () =
  Unix.putenv github_secret_env "secret-of-the-case";
  with_installation
    ~auth_config:
      (with_github_client ~redirect_uri:https_redirect ~client_secret_env:github_secret_env)
  @@ fun env { base; config = _; store = _; multi_account } ->
    Config_boot_overrides.set Env_config_core.http_base_url_name "https://other.example";
    let port = free_port () in
    with_lease multi_account
    @@ fun lease ->
    Alcotest.(check string)
      "the boot under a base URL on another origin"
      "github redirect on https://masc.example, the base URL is on https://other.example"
      (boot_outcome_under lease env ~port multi_account);
    (match
       Server_startup_takeover.account_server_port_holder
         ~run_dir:(owner_dir multi_account)
         ~base_path:base
         ~port
     with
     | Ok None -> ()
     | Ok (Some pid) ->
       Alcotest.failf "pid %d holds the announcement of the port of a boot that stopped" pid
     | Error rejection ->
       Alcotest.fail (Server_startup_takeover.base_path_lock_rejection_to_string rejection));
    Alcotest.(check (option int)) "no port is recorded" None (recorded_port ~base)
;;

let json_of label body =
  match Yojson.Safe.from_string body with
  | json -> json
  | exception Yojson.Json_error detail -> Alcotest.failf "%s: %s: %S" label detail body
;;

(* ---- the console ---- *)

(* Runs [f root] while the assets of the process are read from the
   directory [root] of the case. [bundle] is the files of its dashboard
   bundle, each under its name in the bundle, or [None] for a directory that
   holds no bundle. The checkout the suite runs in then decides no answer. An
   empty value of the variable reads as no value ([Host_config]), so the
   bundle the suite was started with comes back afterwards. *)
let with_assets_directory bundle f =
  let variable = "MASC_ASSETS_DIR" in
  let inherited = Option.value (Sys.getenv_opt variable) ~default:"" in
  let root = Filename.temp_dir "server-accounts-bundle-" "" in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv variable inherited;
      remove_tree root)
    (fun () ->
      (match bundle with
       | None -> ()
       | Some files ->
         let dashboard = Filename.concat root "dashboard" in
         Unix.mkdir dashboard 0o700;
         List.iter (fun (name, bytes) -> write_file (Filename.concat dashboard name) bytes) files);
      Unix.putenv variable root;
      f root)
;;

let with_bundle files f = with_assets_directory (Some files) (fun (_ : string) -> f ())

let holds ~part text =
  let part_length = String.length part in
  let last = String.length text - part_length in
  let rec same_from index offset =
    offset = part_length
    || (Char.equal text.[index + offset] part.[offset] && same_from index (offset + 1))
  in
  let rec from index = index <= last && (same_from index 0 || from (index + 1)) in
  from 0
;;

(* The value of the one header line of this name. *)
let header name lines =
  let prefix = name ^ ": " in
  match
    List.filter_map
      (fun line ->
        if String.starts_with ~prefix (String.lowercase_ascii line)
        then Some (String.sub line (String.length prefix) (String.length line - String.length prefix))
        else None)
      lines
  with
  | [ value ] -> Some value
  | [] | _ :: _ :: _ -> None
;;

(* The directives of a policy, sorted. A nonce of 64 hex digits, as the
   server draws it, reads as [N]: its value differs per answer. *)
let directives policy =
  let hex = function
    | '0' .. '9' | 'a' .. 'f' -> true
    | _ -> false
  in
  let without_nonce token =
    let prefix = "'nonce-" in
    let length = String.length prefix + 64 + 1 in
    if String.starts_with ~prefix token
       && String.length token = length
       && String.ends_with ~suffix:"'" token
       && String.for_all hex (String.sub token (String.length prefix) 64)
    then "'nonce-N'"
    else token
  in
  String.split_on_char ';' policy
  |> List.map (fun directive ->
    String.trim directive
    |> String.split_on_char ' '
    |> List.filter (fun token -> token <> "")
    |> List.map without_nonce
    |> String.concat " ")
  |> List.sort String.compare
;;

(* The nonce of the style-src directive of a policy, without its quotes: 64
   hex digits, as the server draws it, or none. *)
let style_nonce policy =
  let hex = function
    | '0' .. '9' | 'a' .. 'f' -> true
    | _ -> false
  in
  String.split_on_char ';' policy
  |> List.concat_map (fun directive ->
    match String.split_on_char ' ' (String.trim directive) with
    | "style-src" :: sources -> sources
    | _ -> [])
  |> List.find_map (fun source ->
    let prefix = "'nonce-" in
    if String.starts_with ~prefix source && String.ends_with ~suffix:"'" source
    then (
      let value = String.sub source (String.length prefix) (String.length source - String.length prefix - 1) in
      if String.length value = 64 && String.for_all hex value then Some value else None)
    else None)
;;

(* The policy of the dashboard, as [directives] reads it. The whole policy is
   named: a directive that opens the page to another origin, or to inline
   code, does not come in unnoticed. *)
let dashboard_directives =
  [ "base-uri 'none'"
  ; "connect-src 'self'"
  ; "default-src 'none'"
  ; "font-src 'self' data:"
  ; "form-action 'none'"
  ; "frame-ancestors 'none'"
  ; "img-src 'self' data: blob:"
  ; "media-src 'self' blob:"
  ; "object-src 'none'"
  ; "script-src 'self' 'wasm-unsafe-eval'"
  ; "script-src-attr 'none'"
  ; "style-src 'self'"
  ; "style-src-attr 'unsafe-inline'"
  ]
;;
(* The page itself also lets in the sheets that carry the nonce of its
   answer: those of an artifact preview, a srcdoc under the page's policy. *)
let dashboard_page_directives ?editor port =
  let frame =
    Printf.sprintf "frame-src http://127.0.0.1:%d/dashboard/page-frame%s" port
      (Option.fold ~none:"" ~some:(fun address -> " " ^ address) editor)
  in
  List.map
    (function
      | "style-src 'self'" -> "style-src 'self' 'nonce-N'"
      | directive -> directive)
    (frame :: dashboard_directives)
  |> List.sort String.compare
;;

let operator_head = "<!doctype html><head><title>the operator dashboard of the case</title>"
let operator_page = operator_head ^ "</head>"

(* The page as the server answers it under [policy]: the bundle's page with
   the meta of the answer's style nonce at the end of its head. *)
let operator_page_answered policy =
  match style_nonce policy with
  | None -> Alcotest.fail "the dashboard page names no style nonce"
  | Some nonce ->
    operator_head ^ "<meta property=\"csp-nonce\" nonce=\"" ^ nonce ^ "\"></head>"
;;
let operator_script = "export const built = 'the operator dashboard of the case';\n"

(* An Admin who joined and signed in before the server starts, by the clock that
   the server reads. *)
let an_admin_signed_in env ~base ~store =
  let accepted = function
    | Ok value -> value
    | Error _ -> Alcotest.fail "the Admin of the case was refused"
  in
  let now_ms () = int_of_float (Eio.Time.now (Eio.Stdenv.clock env) *. 1000.) in
  let zone =
    accepted
      (Authz_zone.open_at_start
         ~changes:None
         ~now_ms
         ~log_path:(Authz_log.path_of_base_path ~base_path:base)
         ~store_path:store)
  in
  let commit ~author ~kind body =
    let (_ : Authz_zone.committed) =
      accepted (Authz_zone.commit zone { Authz_zone.author; kind; body = accepted body })
    in
    ()
  in
  let user_id = accepted (Authz_types.User_id.of_string "user-of-the-case") in
  let invite_id = accepted (Authz_types.Invite_id.of_string "invite-of-the-case") in
  commit
    ~author:Authz_records.Author.Local_operator
    ~kind:Authz_record.Kind.Invite
    (Authz_invite_event.to_body
       (Authz_invite_event.Issued
          { invite_id
          ; token_digest = Authz_invite_event.Token_digest.of_token "token-of-the-case"
          ; expires_at_ms = now_ms () + 3_600_000
          ; role = Authz_invite_event.Admin
          }));
  commit
    ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human user_id))
    ~kind:Authz_record.Kind.Admission
    (Authz_admission_event.to_body
       { Authz_admission_event.user_id
       ; identity = accepted (Authz_external_identity.google ~sub:"admin-of-the-case")
       ; through = Authz_admission_event.Invite invite_id
       ; membership =
           { workspace_id = workspace
           ; account_home_namespace =
               accepted (Authz_types.Account_home_namespace.of_string "ns-of-the-case")
           }
       });
  accepted
    (Authz_browser_session.issue
       zone
       ~user_id
       ~draw:(fun () -> "session-of-the-case")
       ~replaces:None)
;;

let test_serves_its_table_alone () =
  Unix.putenv github_secret_env "secret-of-the-case";
  with_installation
    ~auth_config:
      (with_github_client ~redirect_uri:https_redirect ~client_secret_env:github_secret_env)
    (fun env { base; config = _; store; multi_account } ->
    let signed_in = an_admin_signed_in env ~base ~store in
    let port = free_port () in
    let net = Eio.Stdenv.net env in
    with_lease multi_account
    @@ fun lease ->
    let serve sw =
      let ready, set_ready = Eio.Promise.create () in
      (* The engine is started on what the boot published, once, and the
         routes do not wait for it. This case starts none: the engine it
         hands back is a promise the case resolves. *)
      let engine_started_on = ref [] in
      (* The layer that holds the engine adds the routes whose subject is a
         Keeper of it; this case supplies one and records what it was given. *)
      let person_keeper_routes_on = ref [] in
      let engine, engine_is_ready = Eio.Promise.create () in
      (* The listening banner is printed from this callback; it is called
         once, on the port that bound, before the server reports ready. *)
      let listening_on = ref [] in
      let ready_before_listening = ref false in
      Eio.Fiber.fork ~sw (fun () ->
        match
          Server_accounts.run
            ~sw
            ~env
            ~address:loopback
            ~port
            ~lease
            ~on_ready:(Eio.Promise.resolve set_ready)
            ~on_listening:(fun ~config ~https ->
              if Eio.Promise.is_resolved ready then ready_before_listening := true;
              listening_on := (config.Http_server_eio.port, Option.is_some https) :: !listening_on)
            ~person_keeper_routes:(fun ~base_path router ->
              person_keeper_routes_on := base_path :: !person_keeper_routes_on;
              router)
            ~start_engine:(fun access ->
              engine_started_on
              := Runtime_account_access.published_access access :: !engine_started_on;
              engine)
            multi_account
        with
        | Ok () -> ()
        | Error refusal -> Alcotest.fail (Server_accounts.refusal_to_string refusal));
      Eio.Promise.await ready;
      Alcotest.(check (list (pair int bool)))
        "the listening callback names the bound port once, with HTTPS off"
        [ port, false ]
        !listening_on;
      Alcotest.(check bool)
        "the listening callback runs before the server reports ready"
        false
        !ready_before_listening;
      (match !engine_started_on with
       | [ Runtime_account_access.Multi_account { zone = _; base_path; now = _ } ] ->
         Alcotest.(check string)
           "the engine starts on the access of the installation"
           (Read.multi_account_base_path multi_account)
           base_path
       | [ Runtime_account_access.Host_tool _ ] ->
         Alcotest.fail "the engine started on Host_tool access"
       | [] -> Alcotest.fail "the engine was not started before the server was ready"
       | _ :: _ :: _ -> Alcotest.fail "the engine was started more than once");
      (match !person_keeper_routes_on with
       | [ base_path ] ->
         Alcotest.(check string)
           "the person Keeper routes are added once, for the installation's base path"
           (Read.multi_account_base_path multi_account)
           base_path
       | [] -> Alcotest.fail "the person Keeper routes were not added"
       | _ :: _ :: _ ->
         Alcotest.fail "the person Keeper routes were added more than once");
      let status, body = request ~net ~port ~meth:"GET" Server_health_paths.health in
      Alcotest.(check int) "GET /health" 200 status;
      (match json_of "GET /health" body with
       | `Assoc fields ->
         Alcotest.(check (option string))
           "the version a command line reads from the health answer"
           (match List.assoc_opt "version" fields with
            | Some (`String version) -> Some version
            | Some _ | None -> None)
           (Server_accounts.health_version body);
         Alcotest.(check (option string))
           "the account mode of the health answer"
           (Some "Multi_account")
           (match List.assoc_opt "account_mode" fields with
            | Some (`String mode) -> Some mode
            | Some _ | None -> None);
         (* Anyone who reaches the listener reads this answer, so the test
            names all of it: a field of the host or of the workspace (the
            build record carries the path of the executable) does not come in
            unnoticed. *)
         Alcotest.(check (list string))
           "the health answer holds the server, its version, the mode and auth_methods, and no more"
           [ "account_mode"; "auth_methods"; "server"; "version" ]
           (List.sort String.compare (List.map fst fields));
         Alcotest.(check bool)
           "auth_methods reports configured OAuth providers"
           true
           (match List.assoc_opt "auth_methods" fields with
            | Some
                (`Assoc
                    [ ("google", `Bool false)
                    ; ("github", `Bool true)
                    ; ("local_operator", `Bool false)
                    ])
              -> true
            | _ -> false);
         Alcotest.(check bool)
           "every scalar field of the health answer is a string"
           true
           (List.for_all
              (fun (name, value) ->
                if String.equal name "auth_methods"
                then true
                else (
                  match value with
                  | `String (_ : string) -> true
                  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> false))
              fields);
         (* Clients read account_mode, server, and version from /health to tell
            an account server apart from an operator masc server. *)
         (match
            ( List.assoc_opt "account_mode" fields
            , List.assoc_opt "server" fields
            , List.assoc_opt "version" fields )
          with
          | Some mode, Some (`String "masc"), Some (`String account_server_version)
            when Masc_domain.account_mode_of_json mode = Some Masc_domain.Multi_account ->
            Alcotest.(check (option string))
              "health reports the version of the account server"
              (Server_accounts.health_version body)
              (Some account_server_version)
          | _ -> Alcotest.failf "unexpected account-server /health payload: %S" body)
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
         Alcotest.failf "the health answer is not an object: %S" body);
      (* The probes say that the listener answers, and that the engine is
         ready and a decision can rest on the zone, and nothing of the
         process: the whole answer is compared. The listener answers before
         the engine is ready, and the server is not ready before it. *)
      let probe ~moment ?retry_after path expected_status expected =
        let status, headers, body = exchange ~net ~port ~meth:"GET" path in
        Alcotest.(check int) (Printf.sprintf "GET %s %s" path moment) expected_status status;
        Alcotest.(check (option string))
          (Printf.sprintf "Retry-After of %s %s" path moment)
          retry_after
          (header "retry-after" headers);
        Alcotest.(check string)
          (Printf.sprintf "the whole answer of %s %s" path moment)
          expected
          (Yojson.Safe.to_string (json_of path body))
      in
      let before = "before the engine is ready" in
      probe ~moment:before Server_health_paths.liveness 200 {|{"live":true}|};
      probe ~moment:before ~retry_after:"1" Server_health_paths.readiness 503 {|{"ready":false}|};
      Eio.Promise.resolve engine_is_ready ();
      probe
        ~moment:"once the engine is ready"
        Server_health_paths.readiness
        200
        {|{"ready":true}|};
      (* Workspace routes are judged by Auth_gate and answer 401 without a
         credential. *)
      List.iter
        (fun (meth, path) ->
          Alcotest.(check int) (meth ^ " " ^ path) 401 (fst (request ~net ~port ~meth path)))
        [ "GET", "/api/v1/status"
        ; "GET", "/graphql"
        ];
      (* The callback of the client of config.json is found by the bytes of
         its path. A path that decodes or resolves to it is not in the table,
         which is why the boot reads the path of a redirect as it is written
         ([test_reads_a_redirect_as_it_is_written]). *)
      Alcotest.(check bool)
        ("GET " ^ Server_login_http.github_callback_path ^ " is in the table")
        true
        (fst (request ~net ~port ~meth:"GET" Server_login_http.github_callback_path) <> 404);
      List.iter
        (fun path ->
          Alcotest.(check int) ("GET " ^ path) 404 (fst (request ~net ~port ~meth:"GET" path)))
        [ "/%61uth/github/callback"
        ; "/auth%2Fgithub/callback"
        ; "/auth/../auth/github/callback"
        ];
      (* Unified MCP transport routes (GET/DELETE/POST /mcp) are mounted on the
         unified table and refuse unauthenticated callers with 401. *)
      List.iter
        (fun meth ->
          Alcotest.(check int)
            (meth ^ " " ^ Server_person_mcp.path)
            401
            (fst (request ~net ~port ~meth Server_person_mcp.path)))
        [ "GET"; "DELETE" ];
      (* The pages of a person are in the table, open, and each answer has
         a script nonce of its own. GitHub is the client of config.json, so
         the button of its login can be pressed. *)
      List.iter
        (fun path ->
          let status, headers, body = exchange ~net ~port ~meth:"GET" path in
          let lower = List.map String.lowercase_ascii headers in
          Alcotest.(check int) ("GET " ^ path) 200 status;
          Alcotest.(check int)
            ("one content security policy with a script nonce on " ^ path)
            1
            (List.length
               (List.filter
                  (String.starts_with ~prefix:"content-security-policy: default-src 'none'; script-src 'nonce-")
                  lower));
          Alcotest.check
            Account_page_reading.outcome
            ("the GitHub login can be started from " ^ path)
            (Ok Account_page_reading.Open)
            (Account_page_reading.login ~start:"/auth/github/start" body))
        [ "/"; Authz_activation.invitation_path ];
      (* The unified dashboard SPA and the /accounts/console redirect. A
         bundle that does not hold index.html answers 503 on /dashboard and
         runs nothing, while /accounts/console redirects cleanly to
         /dashboard#/account. *)
      with_bundle [] (fun () ->
        let status, headers, body =
          exchange ~net ~port ~meth:"GET" Dashboard_link.root
        in
        Alcotest.(check int) "the dashboard of a bundle that does not hold it" 503 status;
        (* The reason goes to the log of the server, not to whoever reaches
           the listener. *)
        (match Server_account_console.unreadable () with
         | None -> Alcotest.fail "a bundle without index.html reads as one that has it"
         | Some reason ->
           Alcotest.(check bool)
             "the page that stands in does not say why"
             false
             (holds ~part:reason body));
        Alcotest.(check (option string))
          "a link of the page that stands in carries no address of this server"
          (Some "same-origin")
          (header "referrer-policy" headers);
        Alcotest.(check (option (list string)))
          "the page that stands in applies its own sheet and runs no script"
          (Some
             [ "base-uri 'none'"
             ; "default-src 'none'"
             ; "form-action 'none'"
             ; "frame-ancestors 'none'"
             ; "style-src 'nonce-N'"
             ])
          (Option.map directives (header "content-security-policy" headers));
        Alcotest.(check (option string))
          "the fallback page is neither stored nor transformed"
          (Some "no-store, no-transform")
          (header "cache-control" headers);
        let redir_status, redir_headers, (_ : string) =
          exchange ~net ~port ~meth:"GET" Server_account_console.page_path
        in
        Alcotest.(check int) "legacy /accounts/console redirects 303" 303 redir_status;
        Alcotest.(check (option string))
          "legacy /accounts/console redirects to /dashboard#/account"
          (Some Server_account_console.console_redirect_target)
          (header "location" redir_headers);
        Alcotest.(check (option string))
          "redirect is not cached"
          (Some "no-store")
          (header "cache-control" redir_headers);
        Alcotest.(check int)
          "a dashboard asset the bundle does not hold"
          404
          (fst (request ~net ~port ~meth:"GET" (Dashboard_link.root ^ "/assets/app.js")));
        Alcotest.(check int)
          "the home page of a server whose bundle holds no dashboard"
          200
          (fst (request ~net ~port ~meth:"GET" "/")));
      (* A directory that holds no bundle: the dashboard page and its assets
         are a 503, and no answer names where the server looked. *)
      with_assets_directory None (fun root ->
        List.iter
          (fun path ->
            let status, body = request ~net ~port ~meth:"GET" path in
            Alcotest.(check int) ("GET " ^ path ^ " without a bundle") 503 status;
            Alcotest.(check bool)
              ("the answer of " ^ path ^ " names no directory of the server")
              false
              (holds ~part:root body))
          [ Dashboard_link.root
          ; Dashboard_link.root ^ "/assets/app.js"
          ]);
      (* A bundle that holds the unified dashboard SPA. *)
      with_bundle
        [ "index.html", operator_page; "assets/operator.js", operator_script ]
        (fun () ->
          let status, headers, body =
            exchange ~net ~port ~meth:"GET" Dashboard_link.root
          in
          Alcotest.(check int) "the unified dashboard" 200 status;
          let policy = Option.value ~default:"" (header "content-security-policy" headers) in
          Alcotest.(check string)
            "it is the dashboard page with the meta of its style nonce"
            (operator_page_answered policy)
            body;
          Alcotest.(check (list string))
            "the strict zero-inline-script CSP of the dashboard, with a style nonce"
            (dashboard_page_directives port)
            (directives policy);
          (let framed address =
             with_excel_editor address (fun () ->
               let (_ : int), headers, (_ : string) =
                 exchange ~net ~port ~meth:"GET" Dashboard_link.root
               in
               directives (Option.value ~default:"" (header "content-security-policy" headers)))
           in
           let editor = "http://office.localhost:8080" in
           Alcotest.(check (list string))
             "the dashboard may also frame the Excel editor that is set up"
             (dashboard_page_directives ~editor port)
             (framed editor);
           Alcotest.(check (list string))
             "but not one that would receive the dashboard's cookies"
             (dashboard_page_directives port)
             (framed "http://127.0.0.1:8080"));
          (let route = "/dashboard/page-frame" in
           let status, headers, document = exchange ~net ~port ~meth:"GET" route in
           Alcotest.(check int) "isolated page frame" 200 status;
           let policy = Option.value ~default:"" (header "content-security-policy" headers) in
           Alcotest.(check (list string)) "only this document runs isolated inline content"
             (List.sort String.compare
                [ "sandbox allow-scripts"; "default-src 'none'"; "frame-ancestors 'self'"
                ; "base-uri 'none'"; "form-action 'none'"; "connect-src 'none'"; "frame-src 'none'"
                ; "script-src 'unsafe-inline'"; "style-src 'unsafe-inline'"; "img-src data:"; "font-src data:"
                ; "media-src data:"; "webrtc 'block'" ])
             (directives policy);
           Alcotest.(check (option string)) "the page may connect to no address"
             (Some "()") (header "connection-allowlist" headers);
           Alcotest.(check (option string)) "frame is never stored"
             (Some "no-store") (header "cache-control" headers);
           let _, with_query = request ~net ~port ~meth:"GET" (route ^ "?page=private") in
           Alcotest.(check string) "preview frame never embeds request data" document with_query);
          (let (_ : int), headers_again, (_ : string) =
             exchange ~net ~port ~meth:"GET" Dashboard_link.root
           in
           match style_nonce policy, Option.bind (header "content-security-policy" headers_again) style_nonce with
           | Some first, Some second ->
             Alcotest.(check bool) "each answer of the page draws its own nonce" false (String.equal first second)
           | None, _ | _, None -> Alcotest.fail "an answer of the dashboard page names no style nonce");
          Alcotest.(check (option string))
            "a browser does not keep the dashboard page, nor does anything between rewrite it"
            (Some "no-store, no-transform")
            (header "cache-control" headers);
          Alcotest.(check (option string))
            "a link to another site carries no address of this server"
            (Some "same-origin")
            (header "referrer-policy" headers);
          (let status, headers, body =
             exchange ~net ~port ~meth:"GET" (Dashboard_link.root ^ "/settings")
           in
           Alcotest.(check int) "a dashboard SPA deep link" 200 status;
           let policy = Option.value ~default:"" (header "content-security-policy" headers) in
           Alcotest.(check string)
             "deep link serves dashboard index.html"
             (operator_page_answered policy)
             body;
           Alcotest.(check (list string))
             "deep link carries the same strict CSP"
             (dashboard_page_directives port)
             (directives policy));
          (let status, headers, body =
             exchange ~net ~port ~meth:"GET" (Dashboard_link.root ^ "/assets/operator.js")
           in
           Alcotest.(check int) "a dashboard asset" 200 status;
           Alcotest.(check string) "it is the dashboard asset, byte for byte" operator_script body;
           Alcotest.(check (option string))
             "it is answered as a script"
             (Some "application/javascript; charset=utf-8")
             (header "content-type" headers);
           Alcotest.(check (option (list string)))
             "a dashboard asset carries the strict CSP"
             (Some dashboard_directives)
             (Option.map directives (header "content-security-policy" headers));
           Alcotest.(check (option string))
             "a browser keeps hashed dashboard assets"
             (Some "public, max-age=31536000, immutable")
             (header "cache-control" headers));
          (* A query names no other file: the page and assets with one are the
             same bytes as without. *)
          (let path = Dashboard_link.root ^ "?from=home" in
           let status, headers, body = exchange ~net ~port ~meth:"GET" path in
           Alcotest.(check int) ("GET " ^ path) 200 status;
           Alcotest.(check string)
             ("the answer of " ^ path ^ " is the same page")
             (operator_page_answered
                (Option.value ~default:"" (header "content-security-policy" headers)))
             body);
          (let path = Dashboard_link.root ^ "/assets/operator.js?v=1" in
           let status, body = request ~net ~port ~meth:"GET" path in
           Alcotest.(check int) ("GET " ^ path) 200 status;
           Alcotest.(check string) ("the answer of " ^ path ^ " is the same bytes") operator_script body);
          (* Traversal attempts and unserved bundle paths stay 404. *)
          List.iter
            (fun path ->
              let status, body = request ~net ~port ~meth:"GET" path in
              Alcotest.(check int) ("GET " ^ path) 404 status;
              Alcotest.(check bool)
                ("no file of the bundle is the answer of " ^ path)
                false
                (List.exists
                   (fun part -> holds ~part body)
                   [ operator_head; operator_script ]))
            [ Dashboard_link.root ^ "/assets/"
            ; Dashboard_link.root ^ "/assets//operator.js"
            ; Dashboard_link.root ^ "/assets/../index.html"
            ; Dashboard_link.root ^ "/assets/../../index.html"
            ; Dashboard_link.root ^ "/assets/..%2findex.html"
            ; Dashboard_link.root ^ "/assets/%2e%2e/index.html"
            ; Dashboard_link.root ^ "/assets/missing.js"
            ]);
      (* SVG favicons must carry default-src 'none' CSP so direct SVG navigation cannot script. *)
      List.iter
        (fun path ->
          let status, headers, body = exchange ~net ~port ~meth:"GET" path in
          Alcotest.(check int) ("GET " ^ path) 200 status;
          Alcotest.(check (option string))
            (path ^ " content-type")
            (Some "image/svg+xml")
            (header "content-type" headers);
          Alcotest.(check (option string))
            (path ^ " carries default-src 'none' CSP")
            (Some "default-src 'none'")
            (header "content-security-policy" headers);
          Alcotest.(check string)
            (path ^ " serves favicon SVG bytes")
            Server_routes_http_pages.favicon_svg
            body)
        [ "/favicon.ico"; "/favicon.svg" ];
      (* The routes of a person and the dashboard bridge are in the table, and a
         request with no credential (or a query-string token on SSE) is refused. *)
      List.iter
        (fun path ->
          Alcotest.(check int)
            ("GET " ^ path ^ " with no credential")
            401
            (fst (request ~net ~port ~meth:"GET" path)))
        [ "/api/v1/auth/whoami"
        ; Auth_preview_keeper.keepers_path
        ; Server_account_dashboard_bridge.observer_events_path
        ; Server_account_dashboard_bridge.observer_events_path ^ "?token=query-cred-rejected"
        ; "/api/v1/status"
        ; "/api/v1/config/schema"
        ];
      Alcotest.(check int)
        "POST /api/v1/config/patch with no credential"
        401
        (fst (request ~net ~port ~meth:"POST" "/api/v1/config/patch"));
      (* A request with a credential is recorded before it is answered, so the
         person who reads the list finds the reading itself in it. *)
      (let program = "the browser of the case" in
       let status, (_ : string list), body =
         exchange
           ~net
           ~port
           ~headers:
             [ ( "Cookie"
               , Authz_browser_request.session_cookie
                 ^ "="
                 ^ Authz_browser_session.Cookie.to_value signed_in )
             ; "User-Agent", program
             ]
           ~meth:"GET"
           Login_session_routes.path
       in
       Alcotest.(check int) ("the sign-ins of the Admin: " ^ body) 200 status;
       match Yojson.Safe.Util.(json_of "the sign-ins" body |> member "sessions" |> to_list) with
       | [ session ] ->
         let open Yojson.Safe.Util in
         Alcotest.(check (option string))
           "the program that asked"
           (Some program)
           (member "client" session |> to_string_option);
         Alcotest.(check bool)
           "worked since the server started"
           true
           (member "last_used_at_ms" session |> to_int
            >= (json_of "the sign-ins" body |> member "recorded_since_ms" |> to_int))
       | sessions ->
         Alcotest.failf "%d sign-ins of an Admin with one: %s" (List.length sessions) body);
      Alcotest.(check int)
        "an MCP message with no credential"
        401
        (fst (request ~net ~port ~meth:"POST" Server_person_mcp.path));
      (* The login routes are in the table. GitHub is the client of
         config.json: a start with no Origin gets as far as the route, which
         refuses it. Google has no member, so its start is the 404 of the
         route, in the words of the route. *)
      Alcotest.(check int)
        "the start of the configured provider, with no Origin"
        403
        (fst (request ~net ~port ~meth:"POST" "/auth/github/start"));
      (* A start from the pages of this server takes a pending login: it is
         sent to the provider with the client of config.json, and the browser
         gets the cookie of the login in flight. *)
      (let status, headers, (_ : string) =
         exchange
           ~net
           ~port
           ~headers:[ "Origin", Printf.sprintf "http://127.0.0.1:%d" port ]
           ~meth:"POST"
           "/auth/github/start"
       in
       let lower = List.map String.lowercase_ascii headers in
       Alcotest.(check int) "the start of the configured provider, from this origin" 303 status;
       Alcotest.(check bool)
         "it goes to the authorization page of GitHub with the client of config.json"
         true
         (List.exists
            (String.starts_with
               ~prefix:
                 "location: https://github.com/login/oauth/authorize?client_id=client-of-the-case&")
            lower);
       Alcotest.(check int)
         "it sets one cookie, of the login in flight"
         1
         (List.length (List.filter (String.starts_with ~prefix:"set-cookie: __host-masc_oidc_txn=") lower)));
      (* The transport of a login makes its connections from the environment
         and under the switch that the boot gave it. *)
      Alcotest.(check bool)
        "the transport of a login has the environment of the process"
        true
        (Option.is_some (Eio_context.get_env_opt ()));
      Alcotest.(check bool)
        "the transport of a login has the switch of the server"
        true
        (Option.is_some (Eio_context.get_switch_opt ()));
      (let status, body = request ~net ~port ~meth:"POST" "/auth/oidc/start" in
       Alcotest.(check int) "the start of a provider with no client" 404 status;
       Alcotest.(check bool)
         "the 404 is the answer of the login route and not of the router"
         false
         (String.equal body (snd (request ~net ~port ~meth:"POST" "/api/v1/status"))));
      Alcotest.(check int)
        "a method the table does not hold for a path it holds"
        405
        (fst (request ~net ~port ~meth:"OPTIONS" Server_health_paths.health));
      Alcotest.(check int)
        "a Host that is not the listener"
        400
        (fst (request ~net ~port ~host:"example.com" ~meth:"GET" Server_health_paths.health));
      (* The host reads the port from the kernel while the server holds the
         lease. This process is the holder, so it is answered from its own
         table; the read through the kernel is a case of the takeover suite. *)
      (match
         Server_startup_takeover.account_server_announcement
           ~run_dir:(owner_dir multi_account)
           ~base_path:base
       with
       | Ok (Some { Server_startup_takeover.pid; port = announced }) ->
         Alcotest.(check int) "the port that is announced" port announced;
         Alcotest.(check int) "the process that announces it" (Unix.getpid ()) pid
       | Ok None -> Alcotest.fail "the server announced no port"
       | Error rejection ->
         Alcotest.fail (Server_startup_takeover.base_path_lock_rejection_to_string rejection));
      (* The CLI of the workspace finds the port without being told. *)
      Alcotest.(check (option int)) "the port the workspace records" (Some port) (recorded_port ~base);
      raise Served
    in
    match
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) seconds_to_serve (fun () ->
        Eio.Switch.run serve)
    with
    | () -> Alcotest.fail "the server returned"
    | exception Served -> ())
;;

let test_login_preflight_reports_structured_reasons_without_secrets () =
  let base_url =
    match
      Server_request_authority.make_trust_policy
        ~bind_host:"127.0.0.1"
        ~bind_port:8935
        ~https_port:None
        ~explicit_base_url:(Some (base_url_of "https://masc.example"))
    with
    | Ok policy -> Some (Server_request_authority.projection_context policy)
    | Error error -> Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
  in
  let sentinel_secret = "synthetic-oauth-client-value-never-leak" in
  let getenv = function
    | "TEST_GITHUB_SECRET_SET" -> Some sentinel_secret
    | "TEST_GOOGLE_SECRET_EMPTY" -> Some ""
    | _ -> None
  in
  let preflight_mismatch =
    Server_account_login.preflight_of_config
      ~getenv
      ~base_url
      { Read.google =
          Some
            { Masc_domain.client_id = "google-id"
            ; redirect_uri = "https://masc.example/auth/oidc/callback"
            ; client_secret = Masc_domain.Client_secret_env "TEST_GOOGLE_SECRET_MISSING"
            }
      ; github =
          Some
            { Masc_domain.client_id = "github-id"
            ; redirect_uri = "https://other.example/auth/github/callback"
            ; client_secret = Masc_domain.Client_secret_env "TEST_GITHUB_SECRET_SET"
            }
      ; slack = None
      ; slack_apps = []
      }
  in
  (match preflight_mismatch.google with
   | Server_account_login.Disabled reason ->
     Alcotest.(check string)
       "google missing secret env code"
       "secret_env_missing"
       (Server_account_login.disabled_reason_code reason)
   | Server_account_login.Enabled -> Alcotest.fail "google should be disabled");
  (match preflight_mismatch.github with
   | Server_account_login.Disabled reason ->
     Alcotest.(check string)
       "github origin mismatch code"
       "redirect_uri_origin_mismatch"
       (Server_account_login.disabled_reason_code reason)
   | Server_account_login.Enabled -> Alcotest.fail "github should be disabled");
  let rendered = Yojson.Safe.to_string (Server_account_login.preflight_to_json preflight_mismatch) in
  let contains_sub ~sub s =
    let n = String.length sub in
    let rec loop i =
      i + n <= String.length s && (String.equal (String.sub s i n) sub || loop (i + 1))
    in
    loop 0
  in
  Alcotest.(check bool) "preflight JSON never leaks secret values" false
    (contains_sub ~sub:sentinel_secret rendered);
  Alcotest.(check bool) "preflight JSON names secret_env_missing" true
    (contains_sub ~sub:"secret_env_missing" rendered);
  Alcotest.(check bool) "preflight JSON names redirect_uri_origin_mismatch" true
    (contains_sub ~sub:"redirect_uri_origin_mismatch" rendered);
  let malformed_redirect =
    { Read.google = None
    ; github =
        Some
          { Masc_domain.client_id = "github-id"
          ; redirect_uri = "https://operator:" ^ sentinel_secret ^ "@masc.example/auth/github/callback"
          ; client_secret = Masc_domain.Client_secret_env "TEST_GITHUB_SECRET_SET"
          }
    ; slack = None
    ; slack_apps = []
    }
  in
  (match Server_account_login.clients_of_config ~getenv malformed_redirect with
   | Error refusal ->
     let message = Server_account_login.refusal_to_string refusal in
     Alcotest.(check bool) "the boot refusal omits credentials from a malformed URL" false
       (contains_sub ~sub:sentinel_secret message);
     Alcotest.(check bool) "the boot refusal retains the malformed redirect code" true
       (contains_sub ~sub:"redirect_uri_malformed" message)
   | Ok _ -> Alcotest.fail "the malformed callback origin must be refused");
  let preflight_malformed =
    Server_account_login.preflight_of_config ~getenv ~base_url malformed_redirect
  in
  (match preflight_malformed.github with
   | Server_account_login.Disabled reason ->
     Alcotest.(check string) "preflight keeps the malformed redirect code"
       "redirect_uri_malformed" (Server_account_login.disabled_reason_code reason)
   | Server_account_login.Enabled -> Alcotest.fail "preflight accepted the malformed callback");
  Alcotest.(check bool) "malformed redirect JSON omits embedded credentials" false
    (contains_sub ~sub:sentinel_secret
       (Yojson.Safe.to_string (Server_account_login.preflight_to_json preflight_malformed)));
  let preflight_empty =
    Server_account_login.preflight_of_config
      ~getenv
      ~base_url
      { Read.google =
          Some
            { Masc_domain.client_id = "google-id"
            ; redirect_uri = "https://masc.example/auth/oidc/callback"
            ; client_secret = Masc_domain.Client_secret_env "TEST_GOOGLE_SECRET_EMPTY"
            }
      ; github = None
      ; slack = None
      ; slack_apps = []
      }
  in
  (match preflight_empty.google, preflight_empty.github with
   | Server_account_login.Disabled google_reason, Server_account_login.Disabled github_reason ->
     Alcotest.(check string)
       "google empty secret code"
       "client_secret_empty"
       (Server_account_login.disabled_reason_code google_reason);
     Alcotest.(check string)
       "github unconfigured code"
       "not_configured"
       (Server_account_login.disabled_reason_code github_reason)
   | Server_account_login.Enabled, Server_account_login.Enabled
   | Server_account_login.Enabled, Server_account_login.Disabled _
   | Server_account_login.Disabled _, Server_account_login.Enabled ->
     Alcotest.fail "both providers should be disabled")
;;

(* A member that names a client_secret_file is built from that file, read at
   the call by the check of every credential file: the environment is not
   asked, so the shell that starts the server does not decide whether its
   login works. A file that is missing or that another user can read is
   refused, and the boot stops on it. *)
let test_builds_a_client_from_its_secret_file () =
  let root = Filename.temp_dir "server-accounts-secret-" "" in
  Fun.protect
    ~finally:(fun () -> remove_tree root)
    (fun () ->
      let path = Filename.concat root "github-client-secret" in
      let configured =
        { Read.google = None
        ; github =
            Some
              { Masc_domain.client_id = "client-of-the-case"
              ; redirect_uri = https_redirect
              ; client_secret = Masc_domain.Client_secret_file path
              }
        ; slack = None
        ; slack_apps = []
        }
      in
      let outcome () =
        match
          Server_account_login.clients_of_config ~getenv:(fun (_ : string) -> None) configured
        with
        | Ok { Server_account_login.google = None; github = Some client; slack = _ } ->
          (* The secret the token request sends: the line, without the
             newline that ends the file. *)
          (match List.assoc_opt "client_secret" (Login_client.token_request_fields client) with
           | Some secret -> "built with " ^ secret
           | None -> "built with no secret")
        | Ok { Server_account_login.google = Some _; github = _; slack = _ }
        | Ok { Server_account_login.google = None; github = None; slack = _ } -> "built another client"
        | Error
            (Server_account_login.Client_secret_file_refused
               { provider = Server_account_login.Github; path = refused; error }) ->
          Alcotest.(check string) "the refusal names the file" path refused;
          Server_account_login.disabled_reason_code
            (Server_account_login.Secret_file_unreadable { path = refused; error })
        | Error refusal -> Server_account_login.refusal_to_string refusal
      in
      Alcotest.(check string) "a missing file" "secret_file_unreadable" (outcome ());
      Out_channel.with_open_gen
        [ Open_wronly; Open_creat; Open_trunc ]
        0o600
        path
        (fun channel -> output_string channel "secret-of-the-file\n");
      Unix.chmod path 0o600;
      Alcotest.(check string)
        "a private file"
        "built with secret-of-the-file"
        (outcome ());
      Out_channel.with_open_gen
        [ Open_wronly; Open_creat; Open_trunc ]
        0o600
        path
        (fun channel -> output_string channel "secret-of-the-file\nsecond-line\n");
      Alcotest.(check string) "a file of two lines" "secret_file_unreadable" (outcome ());
      (match
         Server_account_login.clients_of_config ~getenv:(fun (_ : string) -> None) configured
       with
       | Error
           (Server_account_login.Client_secret_file_refused
              { provider = Server_account_login.Github
              ; path = (_ : string)
              ; error = Runtime_api_key_file.Control_character
              }) -> ()
       | Ok _ | Error _ -> Alcotest.fail "a file of two lines is refused for its control character");
      Out_channel.with_open_gen
        [ Open_wronly; Open_creat; Open_trunc ]
        0o600
        path
        (fun channel -> output_string channel "secret-of-the-file\n");
      Unix.chmod path 0o644;
      Alcotest.(check string) "a file others can read" "secret_file_unreadable" (outcome ());
      match
        Server_account_login.clients_of_config ~getenv:(fun (_ : string) -> None) configured
      with
      | Ok _ -> Alcotest.fail "a file others can read was taken"
      | Error refusal ->
        let message = Server_account_login.refusal_to_string refusal in
        let holds sub =
          let length = String.length sub in
          let rec from index =
            index + length <= String.length message
            && (String.equal (String.sub message index length) sub || from (index + 1))
          in
          from 0
        in
        Alcotest.(check bool) "the refusal names the file" true (holds path);
        Alcotest.(check bool)
          "the refusal holds nothing of the content"
          false
          (holds "secret-of-the-file"))
;;

(* [judge_boot] binds nothing: the port only names the listener of the policy. *)
let judged_port = 8935

(* masc restart asks [judge_boot] before it stops a running server. It judges
   the login clients of the workspace by the functions of the boot: the
   secret through [getenv], then the redirect against the base URL the
   operator set. Each case is one refusal the boot stops on, or none. *)
let test_judges_the_login_clients_as_the_boot_does () =
  let judge ?(getenv = fun (_ : string) -> None) ?operator_base_url base =
    match
      Server_account_login.judge_boot
        ~base_path:base
        ~getenv
        ~operator_base_url:(Option.map base_url_of operator_base_url)
        ~bind_host:"127.0.0.1"
        ~bind_port:judged_port
    with
    | Ok () -> "judged as the boot would start"
    | Error (Server_account_login.Config_refused (_ : Authz_boot_mode.refusal)) ->
      "config.json refused"
    | Error (Server_account_login.Login_refused refusal) ->
      refusal_label (Server_accounts.Login_client_refused refusal)
    | Error
        (Server_account_login.Trust_policy_refused
           (_ : Server_request_authority.trust_policy_error)) -> "trust policy refused"
  in
  let judged ?getenv ?operator_base_url auth_config =
    with_installation
      ~auth_config
      (fun (_ : Eio_unix.Stdenv.base) { base; config = _; store = _; multi_account = _ } ->
        judge ?getenv ?operator_base_url base)
  in
  let github_client =
    with_github_client ~redirect_uri:https_redirect ~client_secret_env:github_secret_env
  in
  let secret name = if String.equal name github_secret_env then Some "secret-of-the-case" else None in
  Alcotest.(check string)
    "no login client"
    "judged as the boot would start"
    (judged no_login_client);
  Alcotest.(check string)
    "the variable is not set in this environment"
    ("github client refused: the variable " ^ github_secret_env ^ " is not set")
    (judged github_client);
  Alcotest.(check string)
    "the variable is set and no base URL is set"
    "judged as the boot would start"
    (judged ~getenv:secret github_client);
  Alcotest.(check string)
    "the redirect is on the base URL"
    "judged as the boot would start"
    (judged ~getenv:secret ~operator_base_url:"https://masc.example" github_client);
  Alcotest.(check string)
    "the base URL is another workspace's"
    "github redirect on https://masc.example, the base URL is on https://other.example"
    (judged ~getenv:secret ~operator_base_url:"https://other.example" github_client);
  (* The installation is judged on its config.json when it is made, so the
     file the boot does not read is written after that. *)
  Alcotest.(check string)
    "config.json holds a member the boot does not read"
    "config.json refused"
    (with_installation
       (fun (_ : Eio_unix.Stdenv.base) { base; config = _; store = _; multi_account = _ } ->
          write_file (Auth.auth_config_file base) {|{"gitlab":{}}|};
          judge base))
;;

let () =
  Alcotest.run
    "server_accounts"
    [ ( "account server"
      , [ Alcotest.test_case
            "a route added after the table is made"
            `Quick
            test_a_route_added_after_the_table_is_made
        ; Alcotest.test_case
            "each request is told before it is answered"
            `Quick
            test_each_request_is_told_before_it_is_answered
        ; Alcotest.test_case
            "the boot stops on an HTTP mode outside its vocabulary"
            `Quick
            test_stops_on_an_http_mode_outside_its_vocabulary
        ; Alcotest.test_case "the boot stops when the store is gone" `Quick test_stops_when_the_store_is_gone
        ; Alcotest.test_case "the boot stops when the store was emptied" `Quick test_stops_when_the_store_was_emptied
        ; Alcotest.test_case
            "the boot stops when the accounts were turned off"
            `Quick
            test_stops_when_the_accounts_were_turned_off
        ; Alcotest.test_case
            "Keeper definitions, named or not, do not stop the boot"
            `Quick
            test_keeper_definitions_do_not_stop_the_boot
        ; Alcotest.test_case
            "the boot stops when the folder of definitions cannot be read"
            `Quick
            test_stops_when_the_folder_of_definitions_cannot_be_read
        ; Alcotest.test_case
            "the boot stops on a Keeper configuration journal"
            `Quick
            test_stops_on_a_keeper_configuration_journal
        ; Alcotest.test_case
            "operator Keeper migration validates the existing definitions"
            `Quick
            test_operator_keeper_migration_preflight
        ; Alcotest.test_case
            "operator Keeper registration validates every selection and is idempotent"
            `Quick
            test_operator_keeper_registration
        ; Alcotest.test_case
            "the boot stops when a login client is refused"
            `Quick
            test_stops_when_a_login_client_is_refused
        ; Alcotest.test_case "the boot stops when the port is taken" `Quick test_stops_when_the_port_is_taken
        ; Alcotest.test_case
            "a redirect is compared with the base URL"
            `Quick
            test_compares_a_redirect_with_the_base_url
        ; Alcotest.test_case
            "compares a redirect with the base URL of runtime.toml"
            `Quick
            test_compares_a_redirect_with_the_base_url_of_the_file
        ; Alcotest.test_case
            "the listener writes no base URL"
            `Quick
            test_the_listener_writes_no_base_url
        ; Alcotest.test_case
            "the boot stops when the port cannot be announced"
            `Quick
            test_stops_when_the_port_cannot_be_announced
        ; Alcotest.test_case
            "the boot stops before it announces when a redirect is refused"
            `Quick
            test_stops_before_it_announces_when_a_redirect_is_refused
        ; Alcotest.test_case
            "a redirect is read as it is written"
            `Quick
            test_reads_a_redirect_as_it_is_written
        ; Alcotest.test_case "Slack sign-in clients follow the installed app" `Quick
            test_keeper_slack_login_clients
        ; Alcotest.test_case
            "login preflight reports structured reasons without leaking secrets"
            `Quick
            test_login_preflight_reports_structured_reasons_without_secrets
        ; Alcotest.test_case
            "a client is built from its secret file"
            `Quick
            test_builds_a_client_from_its_secret_file
        ; Alcotest.test_case
            "the login clients are judged as the boot judges them"
            `Quick
            test_judges_the_login_clients_as_the_boot_does
        ; Alcotest.test_case "it serves its table alone" `Quick test_serves_its_table_alone
        ] )
    ]
;;
