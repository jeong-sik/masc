(* The login run of the Codex walk measurement
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4, condition
   10): a run of its own on a made-up ChatGPT login whose access token has
   expired. The account home holds the login, the walk's home is prepared
   from it the way every walk's home is, and Codex is started in it the way a
   walk starts it: a client that reads the hook listing and ends, then a
   client that runs one turn.

   Codex refreshes an expired login when it starts. What is read afterwards
   is where the refresh went: the refreshes the stand-in was asked for, the
   account home's login file, the two places of the walk's home where links
   were put, and what appeared in the account home.

   The first client is ended as soon as it has answered: its input is closed
   and it is sent SIGTERM. The stand-in issuer answers a refresh late
   ([refresh_answer_delay_s]), the way an issuer over a network does. A Codex
   that answers before its refresh is saved, and ends at once on that signal,
   has lost the refresh: the second client refreshes again with the same
   token, and the two refreshes refuse the candidate. A Codex that goes on to
   finish the refresh before it ends is not told apart from one that saved
   first: the delay is no longer than the time MASC gives a client to end.

   Every token here is made up, and no login of the machine is read: Codex
   gets the walk's home as its home and a user home of this run's own. The
   login names the stand-in as its issuer, and the account's configuration
   names it as the ChatGPT backend and as the model provider. *)

open Codex_asks_first_calls
open Codex_asks_first_turn
module Home = Runtime_verification_codex_home

let token_path = "/oauth/token"
let backend_root = "/backend-api/"
let placed_refresh_token = "made-up-refresh-placed"
let issued_refresh_token = "made-up-refresh-issued"
let made_up_account = "made-up-account"
let made_up_client = "made-up-client"

(* Seconds on either side of now for a token that has expired and one that
   has not. Codex refreshes five minutes before the expiry (RFC §3.8). *)
let token_margin_s = 3600

(* How late the stand-in issuer answers a refresh. On loopback an answer at
   once can be saved before the first client is ended, even by a Codex that
   answers first. *)
let refresh_answer_delay_s = 2.0

(* Codex reads the claims of a token and never checks its signature: any
   three parts that are not empty are a token to it. *)
let made_up_token ~expires =
  let part json =
    Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet (Yojson.Safe.to_string json)
  in
  String.concat
    "."
    [ part (`Assoc [ "alg", `String "none"; "typ", `String "JWT" ])
    ; part
        (`Assoc
            [ "exp", `Int expires
            ; "email", `String "made-up@example.invalid"
            ; ( "https://api.openai.com/auth"
              , `Assoc
                  [ "chatgpt_account_id", `String made_up_account
                  ; "chatgpt_user_id", `String "made-up-user"
                  ; "chatgpt_plan_type", `String "plus"
                  ] )
            ])
    ; "made-up-signature"
    ]
;;

let utc_timestamp seconds =
  let time = Unix.gmtime seconds in
  Printf.sprintf
    "%04d-%02d-%02dT%02d:%02d:%02dZ"
    (time.tm_year + 1900)
    (time.tm_mon + 1)
    time.tm_mday
    time.tm_hour
    time.tm_min
    time.tm_sec
;;

(* The login as Codex keeps it in a home ([auth.json]). The refresh goes to
   the issuer the login itself names, so no environment variable is set for
   it. [last_refresh] is recent: the expired access token alone is what
   makes Codex refresh. *)
let made_up_login ~now ~issuer =
  `Assoc
    [ "auth_mode", `String "chatgpt"
    ; "OPENAI_API_KEY", `Null
    ; ( "tokens"
      , `Assoc
          [ "id_token", `String (made_up_token ~expires:(now + token_margin_s))
          ; "access_token", `String (made_up_token ~expires:(now - token_margin_s))
          ; "refresh_token", `String placed_refresh_token
          ; ( "oauth_provenance"
            , `Assoc [ "issuer", `String issuer; "client_id", `String made_up_client ] )
          ; "account_id", `String made_up_account
          ] )
    ; "last_refresh", `String (utc_timestamp (float_of_int (now - token_margin_s)))
    ]
;;

(* {1 The stand-in the login and the configuration name} *)

type stand_in =
  { port : int
  ; refreshes : string list ref (* the refresh token of each refresh, newest first *)
  ; failures : string list ref
  }

(* A refresh is answered with a login that has not expired. A model request
   is answered with the final answer and no tool call. Codex signed in to
   ChatGPT asks its backend for more (codex-cli 0.179.0: settings, analytics
   events, the model list): each of those is told there is nothing there. *)
let serve ~sw ~net ~clock ~now =
  let refreshes = ref [] in
  let failures = ref [] in
  let failed detail =
    failures := detail :: !failures;
    Cohttp_eio.Server.respond_string ~status:`Bad_request ~body:"" ()
  in
  let json ~status body =
    Cohttp_eio.Server.respond_string
      ~headers:(Http.Header.of_list [ "content-type", "application/json" ])
      ~status
      ~body:(Yojson.Safe.to_string body)
      ()
  in
  let handler _conn request body =
    let raw = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let resource = Http.Request.resource request in
    match Http.Request.meth request with
    | `POST when String.equal resource token_path ->
      (match Yojson.Safe.from_string raw with
       | exception (Yojson.Json_error _ | Yojson.End_of_input) ->
         failed "a login refresh that is not JSON"
       | `Assoc fields ->
         (match List.assoc_opt "refresh_token" fields with
          | Some (`String sent) ->
            refreshes := sent :: !refreshes;
            Eio.Time.sleep clock refresh_answer_delay_s;
            json
              ~status:`OK
              (`Assoc
                  [ "id_token", `String (made_up_token ~expires:(now + token_margin_s))
                  ; "access_token", `String (made_up_token ~expires:(now + token_margin_s))
                  ; "refresh_token", `String issued_refresh_token
                  ])
          | Some _ | None -> failed "a login refresh that names no refresh token")
       | _ -> failed "a login refresh that is not a JSON object")
    | `POST when String.equal resource Provider.responses_path ->
      Cohttp_eio.Server.respond_string
        ~headers:(Http.Header.of_list [ "content-type", "text/event-stream" ])
        ~status:`OK
        ~body:(Provider.stream ~index:0 [ Provider.Message final_answer ])
        ()
    | `POST | `GET | `HEAD | `PUT | `DELETE | `CONNECT | `OPTIONS | `TRACE | `PATCH | `Other _ ->
      json ~status:`Not_found (`Assoc [])
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  match Eio.Net.listening_addr socket with
  | `Unix _ -> Error "the stand-in has no TCP address"
  | `Tcp (_, port) ->
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Cohttp_eio.Server.run
        socket
        (Cohttp_eio.Server.make ~callback:handler ())
        ~on_error:(fun exn -> failures := Printexc.to_string exn :: !failures));
    Ok { port; refreshes; failures }
;;

let address stand_in = Printf.sprintf "http://127.0.0.1:%d" stand_in.port

(* The stand-in is the ChatGPT backend as well as the model provider, so
   what Codex asks its backend for stays on loopback. [Home.prepare] carries
   both settings into the walk's home. *)
let login_account_config stand_in =
  Printf.sprintf "chatgpt_base_url = \"%s%s\"\n" (address stand_in) backend_root
  ^ account_config ~base_url:(address stand_in ^ Provider.api_root)
;;

(* {1 What the run left} *)

let refresh_token_of path =
  match Yojson.Safe.from_file path with
  | exception (Yojson.Json_error _ | Yojson.End_of_input | Sys_error _) -> None
  | login -> Option.bind (member "tokens" login) (string_member "refresh_token")
;;

(* [Home.prepare] puts a link whose target is the account home's file by its
   whole path. The lock's file may not exist, so the two are compared by the
   directory they are in and their name, and the link is not followed. *)
let place_after ~source_home ~home file : Judge.place_after =
  let name = Home.shared_login_file_name file in
  let path = Filename.concat home name in
  let same_directory target =
    match Unix.realpath (Filename.dirname target), Unix.realpath source_home with
    | exception Unix.Unix_error _ -> false
    | there, account -> String.equal there account
  in
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Judge.Changed Judge.Nothing_there
  | { Unix.st_kind = Unix.S_LNK; _ } ->
    let target = Unix.readlink path in
    if (not (Filename.is_relative target))
       && String.equal (Filename.basename target) name
       && same_directory target
    then Judge.Same_link
    else Judge.Changed Judge.Link_elsewhere
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> Judge.Changed Judge.Not_a_link
;;

let names_in directory = Sys.readdir directory |> Array.to_list |> List.sort String.compare

(* {1 The run} *)

let login_run ~env (setting : setting) (candidate : candidate) =
  let in_run detail = "login run: " ^ detail in
  let failed detail = Error (in_run detail) in
  let directory = Filename.concat setting.directory "login" in
  let under = Filename.concat directory in
  let cwd = under "cwd" in
  let user_home = under "user-home" in
  let source_home = under "account" in
  List.iter (fun path -> Unix.mkdir path 0o700) [ directory; cwd; user_home; source_home ];
  let now = int_of_float (Unix.time ()) in
  Eio.Switch.run (fun sw ->
    let clock = Eio.Stdenv.clock env in
    let* stand_in = Result.map_error in_run (serve ~sw ~net:(Eio.Stdenv.net env) ~clock ~now) in
    write_file (Filename.concat source_home "config.toml") (login_account_config stand_in);
    write_file
      (Home.auth_path ~codex_home:source_home)
      (Yojson.Safe.to_string (made_up_login ~now ~issuer:(address stand_in)));
    let placed = names_in source_home in
    let* home =
      Result.map_error in_run (Home.prepare ~purpose:Home.Asks_first ~source_home ~directory ())
    in
    let mgr = Eio.Stdenv.process_mgr env in
    let cwd_path = Eio.Path.(Eio.Stdenv.fs env / cwd) in
    let config =
      { (Client.default_config ()) with
        Client.cli_path = candidate.cli_path
      ; isolated_home = Some home
      ; model = Some candidate.model
      ; native = Runtime_native_tools.Native_none
      ; user_home = Some user_home
      }
    in
    let* trusted =
      Result.map_error
        (fun error -> in_run (Client.error_to_string error))
        (Client.read_pre_tool_hook
           ~mgr
           ~clock
           ~cwd:cwd_path
           ~account:setting.account
           config
           (desk_hook setting))
    in
    let session = desk_session setting Refuses in
    let ended =
      Fun.protect ~finally:session.close (fun () ->
        Eio.Time.with_timeout clock (float_of_int setting.limits.turn_s) (fun () ->
          Ok
            (Client.run_turn
               ~thread:Client.Ephemeral
               ~mgr
               ~clock
               ~cwd:cwd_path
               ~on_thread_ready:session.on_thread_ready
               ~account:setting.account
               { config with pre_tool_hook = Some trusted }
               ~prompt:"Probe."
               ~images:[])))
    in
    match !(stand_in.failures), ended with
    | (_ :: _ as failures), _ -> failed ("the stand-in failed: " ^ String.concat "; " failures)
    | [], Error `Timeout -> failed "the turn did not end in time"
    | [], Ok (Error error) -> failed (Client.error_to_string error)
    | [], Ok (Ok (_ : Client.turn_result)) ->
      (* Both clients have been reaped: nothing writes the homes any more. *)
      (match
         { Judge.placed_refresh_token
         ; issued_refresh_token
         ; refresh_tokens_sent = List.rev !(stand_in.refreshes)
         ; account_refresh_token_after =
             refresh_token_of (Home.auth_path ~codex_home:source_home)
         ; login_file_after = place_after ~source_home ~home Home.Login
         ; writer_lock_after = place_after ~source_home ~home Home.Writer_lock
         ; account_home_added =
             List.filter (fun name -> not (List.mem name placed)) (names_in source_home)
         }
       with
       | run -> Ok run
       | exception Unix.Unix_error (error, _, name) ->
         failed (Printf.sprintf "%s could not be read: %s" name (Unix.error_message error))
       | exception Sys_error detail -> failed ("what the run left could not be read: " ^ detail)))
;;
