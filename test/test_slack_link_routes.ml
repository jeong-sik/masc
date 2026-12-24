(* The Slack link routes against the writer zone on real files, with Slack
   played by the test: the first Admin joins through an invitation, a Member
   through the allowlist, and each links, lists and unlinks Slack accounts as
   a browser would. The ID token is signed with an RSA key made for the run.
   Each case bootstraps a fresh installation in a temporary directory. No
   network. *)

open Authz_types
open Authz_records
module B = Authz_bootstrap
module Bs = Authz_browser_session
module E = Authz_invite_event
module Q = Authz_browser_request
module R = Login_routes
module S = Slack_link_routes
module Z = Authz_zone

let start_ms = 1_700_000_000_000
let admin_token = String.make 64 'a'
let client_id = "fixture-client.slack"
let team = "T0FIXTURE1"
let user = "U0FIXTURE1"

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

(* ---- Slack, played by the test ---- *)

let jwks = Slack_id_token_fixture.jwks
let sign = Slack_id_token_fixture.sign

(* What Slack answers the next code with: the account the person signs in
   as, and the nonce the page sent it. [refuses] makes the token endpoint
   answer [ok: false]. [during_exchange] runs while the token endpoint
   answers, as something the server does not wait for would. *)
type slack =
  { mutable nonce : string
  ; mutable audience : string
  ; mutable inspect_exchange : string -> unit
  ; mutable slack_user : string
  ; mutable slack_team : string
  ; mutable refuses : bool
  ; mutable during_exchange : unit -> unit
  }

let slack_side () =
  { nonce = ""; audience = client_id; inspect_exchange = ignore; slack_user = user; slack_team = team; refuses = false; during_exchange = ignore }
;;

let slack_get ~url ~headers:_ =
  if String.equal url Oidc_slack.jwks_uri
  then Ok { Login_transport.status = 200; headers = []; body = jwks () }
  else Alcotest.failf "a GET of %s" url
;;

let slack_post slack ~clock ~url ~headers:_ ~body =
  if not (String.equal url Oidc_slack.token_endpoint) then Alcotest.failf "a POST to %s" url;
  slack.inspect_exchange body;
  slack.during_exchange ();
  let now_s = !clock / 1000 in
  let answer =
    if slack.refuses
    then [ "ok", `Bool false; "error", `String "invalid_code" ]
    else
      [ "ok", `Bool true
      ; ( "id_token"
        , `String
            (sign
               [ "iss", `String Oidc_slack.issuer
               ; "aud", `String slack.audience
               ; "sub", `String "sub-not-the-user-id"
               ; "nonce", `String slack.nonce
               ; "iat", `Int now_s
               ; "exp", `Int (now_s + 3600)
               ; "https://slack.com/team_id", `String slack.slack_team
               ; "https://slack.com/user_id", `String slack.slack_user
               ]) )
      ]
  in
  Ok { Login_transport.status = 200; headers = []; body = Yojson.Safe.to_string (`Assoc answer) }
;;

let slack_client =
  get_ok
    (Login_client.make
       ~client_id
       ~client_secret:"fixture-secret"
       ~redirect_uri:("https://masc.example" ^ S.callback_path))
;;

(* ---- the installation ---- *)

type installation =
  { routes : S.t
  ; zone : Z.t
  ; log_path : string
  ; store_path : string
  ; clock : int ref  (** Milliseconds since the epoch, read by the routes. *)
  ; slack : slack
  ; admin : Bs.Cookie.t
  ; admin_id : User_id.t
  ; member : Bs.Cookie.t
  }

let fresh = ref 0

let draw () =
  incr fresh;
  Printf.sprintf "%064x" !fresh
;;

let sign_in zone ?invite identity =
  Authz_login.sign_in zone ~now_ms:(fun () -> start_ms) ~draw ~identity ~invite
;;

let session_for zone user_id =
  match Bs.issue zone ~user_id ~draw ~replaces:None with
  | Ok cookie -> cookie
  | Error error -> Alcotest.failf "no session: %s" (Authz_write.error_to_string error)
;;

let instant_of_ms ms =
  match Ptime.of_float_s (Float.of_int ms /. 1000.) with
  | Some instant -> instant
  | None -> Alcotest.fail "the clock left the range of Ptime"
;;

let request ?(method_ = Q.Unsafe) ?(csrf = true) cookie =
  { Q.method_
  ; session_cookie =
      (match cookie with
       | None -> Q.No_cookie
       | Some cookie -> Q.One_cookie (Bs.Cookie.to_value cookie))
  ; bearer = false
  ; query_credential = false
  ; origin = Q.Same_origin
  ; csrf = (if csrf then Option.map Bs.csrf_token cookie else None)
  }
;;

let read cookie = request ~method_:Q.Safe ~csrf:false cookie

let with_installation ?(configured = true) f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "slack-link-routes-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
        let base = Filename.concat root "base" in
        Unix.mkdir base 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        let clock = ref start_ms in
        let now_ms () = !clock in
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
        let log_path = Authz_log.path_of_base_path ~base_path:base in
        match Z.open_at_start ~changes:None ~now_ms ~log_path ~store_path:store with
        | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        | Ok zone ->
          (match
             Z.commit
               zone
               { Z.author = Author.Local_operator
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
           | Error error -> Alcotest.failf "invitation refused: %s" (Z.error_to_string error));
          let admin_id =
            match
              sign_in
                zone
                ~invite:(E.Token_digest.of_token admin_token)
                (get_ok (Authz_external_identity.google ~sub:"111"))
            with
            | Ok (Authz_login.Admitted { user_id; _ }) -> user_id
            | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "the first Admin did not join"
          in
          let admin = session_for zone admin_id in
          let slack = slack_side () in
          let login =
            { R.zone
            ; transactions = Oidc_login_transaction.create ()
            ; google = None
            ; github = None
            ; get = slack_get
            ; post = slack_post slack ~clock
            ; now = (fun () -> instant_of_ms !clock)
            ; draw
            }
          in
          let registered =
            Login_allowlist_routes.register
              login
              (request (Some admin))
              ~body:{|{"provider":"github","user_id":7}|}
          in
          if R.status_code registered.R.status <> 200
          then Alcotest.failf "the Member was not registered: %s" registered.R.body;
          let member =
            match sign_in zone (get_ok (Authz_external_identity.github ~user_id:7)) with
            | Ok (Authz_login.Admitted { user_id; _ }) -> session_for zone user_id
            | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "the Member did not join"
          in
          let routes =
            { S.login
            ; slack =
                (if configured
                 then
                   Some { S.clients = { shared = Some slack_client; apps = [ "A1", slack_client ] }
                        ; cache = Oidc_slack_exchange.cache () }
                 else None)
            ; installation = (fun _ ->
                Some { Oidc_login_transaction.Slack_link.app_id = "A1"; team_id = get_ok (Slack_team_id.of_string team) })
            ; codes = Slack_account.Link_codes.create ()
            ; owner_codes = Slack_account.Owner_codes.create ()
            }
          in
          f { routes; zone; log_path; store_path = store; clock; slack; admin; admin_id; member }))
;;

(* ---- what a browser does ---- *)

let code (answer : R.answer) = R.status_code answer.status

let header_values name (answer : R.answer) =
  List.filter_map
    (fun (key, value) -> if String.equal key name then Some value else None)
    answer.headers
;;

(* The value a [set-cookie] gives the cookie [name]: [Some ""] for a clear. *)
let cookie_set ~name answer =
  let prefix = name ^ "=" in
  List.find_map
    (fun header ->
      if String.starts_with ~prefix header
      then (
        let rest = String.sub header (String.length prefix) (String.length header - String.length prefix) in
        Some (List.hd (String.split_on_char ';' rest)))
      else None)
    (header_values "set-cookie" answer)
;;

(* Starts a link as the person of [cookie], and has Slack sign in the
   browser as [slack_user]: the transaction cookie and the query Slack sends
   the browser back with. *)
let started ?(body = "{}") t cookie =
  let answer = S.start t.routes (request (Some cookie)) ~body in
  Alcotest.(check int) "Slack authorization started" 200 (code answer);
  let url =
    match Yojson.Safe.from_string answer.R.body with
    | `Assoc [ ("authorization_url", `String url) ] -> Uri.of_string url
    | _ -> Alcotest.fail "missing Slack authorization URL"
  in
  let param name =
    match Uri.get_query_param url name with
    | Some value -> value
    | None -> Alcotest.failf "no %s in the authorization URL" name
  in
  t.slack.nonce <- param "nonce";
  let transaction =
    match cookie_set ~name:Q.transaction_cookie answer with
    | Some value when not (String.equal value "") -> value
    | Some _ | None -> Alcotest.fail "no transaction cookie"
  in
  transaction, param "state", url
;;

let came_back ?(session_cookie = Q.No_cookie) ?query t (transaction, state, (_ : Uri.t)) =
  let query = Option.value query ~default:[ "code", "code-1"; "state", state ] in
  let answer = S.callback t.routes ~transaction_cookie:(Some transaction) ~session_cookie ~query in
  Alcotest.(check (option string))
    "the transaction cookie is cleared"
    (Some "")
    (cookie_set ~name:Q.transaction_cookie answer);
  answer
;;

(* The links of the person of [cookie] as (id, team, user). *)
let links t cookie =
  let answer = S.list t.routes (read (Some cookie)) in
  Alcotest.(check int) ("listed: " ^ answer.R.body) 200 (code answer);
  match Yojson.Safe.from_string answer.R.body with
  | `Assoc [ ("slack_links", `List links); ("connect", `Bool (_ : bool)) ] ->
    List.map
      (function
        | `Assoc
            [ ("link_id", `String link_id); ("team_id", `String team); ("slack_user_id", `String user) ] ->
          link_id, team, user
        | entry -> Alcotest.failf "a listed link %s" (Yojson.Safe.to_string entry))
      links
  | _ -> Alcotest.failf "no list in %S" answer.R.body
;;

let accounts t cookie = List.map (fun (_, team, user) -> team ^ "/" ^ user) (links t cookie)

(* Ends the session of [cookie], as its person signing out does. *)
let sign_out t cookie =
  match Z.read t.zone with
  | Error uncertain -> Alcotest.fail (Z.uncertain_to_string uncertain)
  | Ok trusted ->
    (match Bs.authenticate trusted ~now_ms:!(t.clock) cookie with
     | Error refusal -> Alcotest.fail (Bs.refusal_to_string refusal)
     | Ok { Bs.user_id; session_id; expires_at_ms = _ } ->
       (match Bs.sign_out t.zone ~user_id session_id with
        | Ok () -> ()
        | Error error -> Alcotest.fail (Authz_write.error_to_string error)))
;;

(* ---- the cases ---- *)

let app app_id workspace =
  Some { Oidc_login_transaction.Slack_link.app_id; team_id = get_ok (Slack_team_id.of_string workspace) }
;;

let with_app_clients t ?shared apps =
  let slack =
    Some { S.clients = { shared; apps }; cache = Oidc_slack_exchange.cache () }
  in
  { t with routes = { t.routes with slack } }
;;

let app_client ?(host = "masc.example") name =
  get_ok (Login_client.make ~client_id:name ~client_secret:("fixture-" ^ name)
            ~redirect_uri:("https://" ^ host ^ S.callback_path))
;;

let owner_through_a_local_app () =
  with_installation ~configured:false (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let body = {|{"keeper":"luna"}|} in
    let start t cookie body = S.start t.routes (request (Some cookie)) ~body in
    let missing t =
      let answer = start t t.admin body in
      Alcotest.(check int) "no client for this app" 503 (code answer);
      Alcotest.(check string) "tell the manager what is missing" "slack_keeper_login_unavailable"
        Yojson.Safe.Util.(to_string (member "code" (Yojson.Safe.from_string answer.R.body)))
    in
    missing t;
    let client = app_client "in-this-workspace" in
    let other = "A2", app_client "elsewhere" in
    missing (with_app_clients t [ other ]);
    let t = with_app_clients t [ other; "A1", client ] in
    let listed = S.list t.routes (read (Some t.admin)) in
    Alcotest.(check bool) "no personal OAuth" false
      Yojson.Safe.Util.(to_bool (member "connect" (Yojson.Safe.from_string listed.R.body)));
    List.iter
      (fun payload -> Alcotest.(check int) "no personal start" 404 (code (start t t.admin payload)))
      [ "{}"; {|{"return":"dashboard"}|} ];
    Alcotest.(check int) "manager only" 403 (code (start t t.member body));
    Alcotest.(check int) "the browser cannot select a client" 400
      (code (start t t.admin {|{"keeper":"luna","client_id":"elsewhere"}|}));
    let ((_, _, url) as transaction) = started ~body t t.admin in
    let selected = Login_client.client_id client in
    Alcotest.(check (option string)) "local client" (Some selected)
      (Uri.get_query_param url "client_id");
    Alcotest.(check (option string)) "local workspace" (Some team)
      (Uri.get_query_param url "team");
    Alcotest.(check bool) "no secret in the browser" true
      (Option.is_none (Uri.get_query_param url "client_secret"));
    t.slack.audience <- selected;
    t.slack.inspect_exchange <- (fun body ->
      let fields = Uri.query_of_encoded body in
      List.iter (fun (key, value) ->
        Alcotest.(check bool) ("exchange uses original " ^ key) true
          (List.assoc_opt key fields = Some [ value ]))
        (Login_client.token_request_fields client));
    Alcotest.(check int) "owner in a workspace without a shared login app" 200
      (code (came_back t transaction));
    Alcotest.(check bool) "pinned" true
      (Option.is_some (Authz_state.slack_owner (Z.snapshot t.zone).state keeper)))
;;

let owner_login_requires_the_verified_app () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let body = {|{"keeper":"luna"}|} in
    let missing apps =
      let t = with_app_clients t ~shared:slack_client apps in
      let response = S.start t.routes (request (Some t.admin)) ~body in
      Alcotest.(check int) "no client for the verified app" 503 (code response);
      Alcotest.(check string) "missing setup" "slack_keeper_login_unavailable"
        Yojson.Safe.Util.(to_string (member "code" (Yojson.Safe.from_string response.R.body)));
      Alcotest.(check (list string)) "no login transaction" [] (header_values "set-cookie" response);
      let _, _, personal = started t t.admin in
      Alcotest.(check (option string)) "personal OAuth still available" (Some client_id)
        (Uri.get_query_param personal "client_id")
    in
    missing [];
    missing [ "A2", app_client "a-different-app" ];
    Alcotest.(check bool) "no implicit owner" true
      (Option.is_none (Authz_state.slack_owner (Z.snapshot t.zone).state keeper)))
;;

let owner_login_cannot_change_clients () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let body = {|{"keeper":"luna"}|} and local = app_client "local" in
    let configured client = with_app_clients t ~shared:slack_client [ "A1", client ] in
    let both = configured local in
    let _, _, account = started both t.admin in
    Alcotest.(check (option string)) "personal route stays shared" (Some client_id)
      (Uri.get_query_param account "client_id");
    let exchanged = ref 0 in
    t.slack.during_exchange <- (fun () -> incr exchanged);
    let refused after =
      let ((_, _, url) as transaction) = started ~body both t.admin in
      Alcotest.(check (option string)) "owner uses the app client" (Some "local")
        (Uri.get_query_param url "client_id");
      Alcotest.(check int) "client or installation changed" 503 (code (came_back after transaction))
    in
    refused t;
    refused (with_app_clients t ~shared:local []);
    refused (configured (app_client "changed"));
    refused (configured (app_client ~host:"elsewhere.example" "local"));
    refused { both with routes = { both.routes with installation = (fun _ -> app "A2" team) } };
    Alcotest.(check int) "no code sent after a change" 0 !exchanged;
    Alcotest.(check int) "a token for the shared client is refused" 401
      (code (came_back both (started ~body both t.admin)));
    Alcotest.(check int) "exchanged once" 1 !exchanged;
    Alcotest.(check bool) "no owner" true
      (Option.is_none (Authz_state.slack_owner (Z.snapshot t.zone).state keeper));
    Alcotest.(check (list string)) "no side-effect link" [] (accounts t t.admin))
;;

let owner_checks_the_installation () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let body = {|{"keeper":"luna"}|} in
    let current = ref None in
    let t = { t with routes = { t.routes with S.installation = (fun _ -> !current) } } in
    let start body = S.start t.routes (request (Some t.admin)) ~body |> code in
    let unavailable = S.start t.routes (request (Some t.admin)) ~body in
    Alcotest.(check int) "no verified app" 503 (code unavailable);
    Alcotest.(check string) "remedy for the dashboard" "slack_keeper_app_unavailable"
      Yojson.Safe.Util.(to_string (member "code" (Yojson.Safe.from_string unavailable.R.body)));
    Alcotest.(check int) "cannot supply an app from the browser" 400
      (start {|{"keeper":"luna","app":"A1","team":"T0FIXTURE1"}|});
    let check_refusal before after status =
      current := before;
      let ((_, _, url) as transaction) = started ~body t t.admin in
      Alcotest.(check (option string)) "sign in to the verified installation"
        (Option.map
           (fun (app : Oidc_login_transaction.Slack_link.installation) ->
              Slack_team_id.to_string app.team_id)
           before)
        (Uri.get_query_param url "team");
      current := after;
      Alcotest.(check int) "installation required at callback" status (code (came_back t transaction));
      Alcotest.(check bool) "no registration" true
        (Option.is_none (Authz_state.slack_owner (Z.snapshot t.zone).state keeper));
      Alcotest.(check (list string)) "no incidental link" [] (accounts t t.admin)
    in
    let first = app "A1" team and other = app "A1" "T0OTHER" in
    check_refusal first None 503;
    check_refusal first (app "A2" team) 503;
    check_refusal first other 503;
    check_refusal other other 403;
    current := first;
    let transaction = started ~body t t.admin in
    current := app "A1" team;
    Alcotest.(check int) "token rotation preserves the same installation" 200
      (code (came_back t transaction)))
;;

let owner_rechecks_before_writing () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let body = {|{"keeper":"luna"}|} in
    let current = ref None in
    let installation _ = !current in
    let read_file path = In_channel.with_open_bin path In_channel.input_all in
    let attempt ~zone ~draw =
      current := app "A1" team;
      let login = { t.routes.login with R.zone; draw } in
      let t = { t with zone; routes = { t.routes with login; installation } } in
      let transaction = started ~body t t.admin in
      let log = read_file t.log_path and store = read_file t.store_path in
      let before = accounts t t.admin in
      Alcotest.(check int) "app changed before registration" 503 (code (came_back t transaction));
      Alcotest.(check bool) "no reserved owner" true
        (Option.is_none (Authz_slack_link_state.registration (Z.snapshot zone).state.slack_links keeper));
      Alcotest.(check (list string)) "links unchanged" before (accounts t t.admin);
      Alcotest.(check bool) "no record" true (String.equal log (read_file t.log_path));
      Alcotest.(check bool) "no intent" true (String.equal store (read_file t.store_path))
    in
    attempt ~zone:t.zone ~draw:(fun () -> current := app "A2" "T0OTHER"; draw ());
    (* Reusing a personal link draws no new ID. Change the installation
       when the writer reads its clock, after acquiring both locks. *)
    Alcotest.(check int) "personal link" 200 (code (came_back t (started t t.admin)));
    let now_ms () = current := None; !(t.clock) in
    let zone = get_ok (Z.open_at_start ~changes:None ~now_ms ~log_path:t.log_path ~store_path:t.store_path) in
    attempt ~zone ~draw:(fun () -> Alcotest.fail "an existing link needs no new id"))
;;

(* A logout can complete after Slack has replied, while this callback
   prepares the record or waits for the writer. Its session must still be
   active at the time of that record, even if no new link id is needed. *)
let logout_before_link_write body () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let transaction = started ~body t t.admin in
    let draw () = sign_out t t.admin; draw () in
    let login = { t.routes.login with R.draw } in
    let t = { t with routes = { t.routes with login } } in
    Alcotest.(check int) "signed out before write" 401 (code (came_back t transaction));
    let state = (Z.snapshot t.zone).state in
    Alcotest.(check bool) "no owner reservation" true
      (Option.is_none (Authz_slack_link_state.registration state.slack_links keeper));
    Alcotest.(check bool) "no account link" true
      (Authz_slack_link_state.links_of state.slack_links t.admin_id = []))
;;

let expired_session_cannot_promote_an_existing_link ~when_expired () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    Alcotest.(check int) "existing personal link" 200 (code (came_back t (started t t.admin)));
    let transaction = started ~body:{|{"keeper":"luna"}|} t t.admin in
    let trusted = get_ok (Z.read t.zone) in
    let session = get_ok (Bs.authenticate trusted ~now_ms:!(t.clock) t.admin) in
    (* The record timestamp and the final guard can straddle expiry.
       Only the writer clock advances. The browser checks have already run. *)
    let record_time = ref true in
    let now_ms () =
      let drafting = !record_time in
      record_time := false;
      match when_expired with
      | `Before_record -> session.expires_at_ms
      | `Before_write -> if drafting then session.expires_at_ms - 1 else session.expires_at_ms
    in
    let zone = get_ok (Z.open_at_start ~changes:None ~now_ms
        ~log_path:t.log_path ~store_path:t.store_path) in
    let draw () = Alcotest.fail "an existing link needs no new id" in
    let login = { t.routes.login with R.zone; draw } in
    let t = { t with zone; routes = { t.routes with login } } in
    let read path = In_channel.with_open_bin path In_channel.input_all in
    let log = read t.log_path and store = read t.store_path in
    Alcotest.(check int) "expired at the write" 401 (code (came_back t transaction));
    Alcotest.(check bool) "no permanent owner" true
      (Option.is_none (Authz_slack_link_state.registration (Z.snapshot zone).state.slack_links keeper));
    Alcotest.(check bool) "unchanged personal link" true (String.equal log (read t.log_path));
    Alcotest.(check bool) "no new intent" true (String.equal store (read t.store_path)))
;;

let owner_recovery_preserves_the_original_workspace () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let login workspace =
      let installation _ = app "A1" workspace in
      let t = { t with routes = { t.routes with installation } } in
      t.slack.slack_team <- workspace;
      code (came_back t (started ~body:{|{"keeper":"luna"}|} t t.admin))
    in
    let owner () = Authz_state.slack_owner (Z.snapshot t.zone).state keeper in
    Alcotest.(check int) "first verified sign-in" 200 (login team);
    let previous, _ = Option.get (owner ()) in
    get_ok (Authz_slack_link.unlink t.zone ~person:t.admin_id previous.link_id);
    Alcotest.(check int) "same app and user id in another workspace" 403 (login "T0OTHER");
    Alcotest.(check bool) "still suspended" true (Option.is_none (owner ()));
    Alcotest.(check (list string)) "no incidental personal link" [] (accounts t t.admin);
    Alcotest.(check int) "restore original account and workspace" 200 (login team);
    let current, account = Option.get (owner ()) in
    Alcotest.(check bool) "new grant lifetime" false (Slack_link_id.equal previous.link_id current.link_id);
    Alcotest.(check string) "original workspace" team (Slack_team_id.to_string account.team_id);
    Alcotest.(check string) "original Slack user" user (Slack_user_id.to_string account.slack_user_id))
;;

let a_registration_does_not_follow_the_app () =
  with_installation (fun t ->
    let engine_name = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator engine_name);
    let first = app_client "first" and second = app_client "second" in
    let current = ref (app "A1" team) in
    let t = with_app_clients t [ "A1", first; "A2", second ] in
    let t = { t with routes = { t.routes with installation = (fun _ -> !current) } } in
    let body = {|{"keeper":"luna"}|} in
    let owner zone = Option.get (Authz_state.slack_owner (Z.snapshot zone).state engine_name) in
    let sign_in app_id client =
      current := app app_id team;
      t.slack.audience <- Login_client.client_id client;
      Alcotest.(check int) "the first manager may reauthenticate" 200
        (code (came_back t (started ~body t t.admin)));
      let binding, _ = owner t.zone in
      Alcotest.(check string) "the verified App ID was persisted" app_id
        (Slack_app_id.to_string binding.app_id);
      binding
    in
    let original = sign_in "A1" first in
    let team_id = get_ok (Slack_team_id.of_string team) in
    let slack_user_id = get_ok (Slack_user_id.of_string "U0GUEST") in
    let invite owner_link =
      let subject = Authz_slack_guest_event.By_code { team_id; slack_user_id; owner_link } in
      Authz_slack_guest.grant t.zone ~author:t.admin_id ~engine_name ~subject ~draw
    in
    let admitted zone =
      let trusted = get_ok (Z.read zone) in
      Result.is_ok (Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id)
    in
    ignore (get_ok (invite original.owner_link));
    let renewed = sign_in "A1" first in
    Alcotest.(check bool) "same app and link retain invitations" true
      (Authz_record.Hash.equal original.owner_link renewed.owner_link && admitted t.zone);
    Alcotest.(check bool) "same team does not prove same installation" false
      (Authz_slack_link_state.matches_installation (owner t.zone) ~app_id:"A2" ~team_id:team);
    let replaced = sign_in "A2" second in
    Alcotest.(check bool) "the personal account link is unaffected" true
      (Slack_link_id.equal replaced.link_id original.link_id);
    Alcotest.(check bool) "guests do not move with the owner" false (admitted t.zone);
    ignore (sign_in "A1" first);
    Alcotest.(check bool) "restoring the first app cannot reuse a pending invite" true
      (Result.is_error (invite original.owner_link));
    let reopened =
      get_ok (Z.open_at_start ~changes:None ~now_ms:(fun () -> !(t.clock))
        ~log_path:t.log_path ~store_path:t.store_path) in
    Alcotest.(check bool) "replaying the log cannot restore a former grant" false (admitted reopened);
    let current, _ = owner reopened in
    Alcotest.(check bool) "the log replays the same scope" true
      (Authz_record.Hash.equal current.owner_link (fst (owner t.zone)).owner_link);
    ignore (get_ok (invite current.owner_link));
    Alcotest.(check bool) "the owner can invite again" true (admitted t.zone))
;;

let scoped_oauth_owns_only_the_requested_keeper () =
  with_installation (fun t ->
    let engine_name = get_ok (Engine_name.of_string "luna") in
    let other = get_ok (Engine_name.of_string "sol") in
    List.iter
      (fun engine -> get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator engine))
      [ engine_name; other ];
    let other_app = ref (app "A2" "T0OTHER") in
    let queried = ref Engine_name.Set.empty in
    let installation engine =
      queried := Engine_name.Set.add engine !queried;
      if Engine_name.equal engine engine_name then app "A1" team
      else if Engine_name.equal engine other then !other_app
      else None
    in
    let t = { t with routes = { t.routes with installation } } in
    let owner () = Authz_state.slack_owner (Z.snapshot t.zone).state engine_name in
    let body = {|{"keeper":"luna"}|} in
    Alcotest.(check int) "member cannot start on an operator Keeper" 403
      (code (S.start t.routes (request (Some t.member)) ~body));
    let ((_, _, account_url) as account_link) = started t t.admin in
    Alcotest.(check (option string)) "personal link has no installation" None
      (Uri.get_query_param account_url "team");
    Alcotest.(check int) "account link" 200 (code (came_back t account_link));
    Alcotest.(check bool) "no implicit registration" true (Option.is_none (owner ()));
    let transaction = started ~body t t.admin in
    other_app := app "A3" "T0NEW";
    Alcotest.(check int) "the other app may change" 200 (code (came_back t transaction));
    Alcotest.(check bool) "only the requested Keeper was queried" true
      (Engine_name.Set.equal (Engine_name.Set.singleton engine_name) !queried);
    Alcotest.(check bool) "the other Keeper has no registration" true
      (Option.is_none (Authz_slack_link_state.registration (Z.snapshot t.zone).state.slack_links other));
    let _, first = Option.get (owner ()) in
    Alcotest.(check string) "verified account" user (Slack_user_id.to_string first.slack_user_id);
    t.slack.slack_user <- "U0FIXTURE2";
    Alcotest.(check int) "cannot replace it" 403 (code (came_back t (started ~body t t.admin)));
    Alcotest.(check (list string)) "no second link" [ team ^ "/" ^ user ] (accounts t t.admin);
    let reopened =
      get_ok (Z.open_at_start ~changes:None ~now_ms:(fun () -> !(t.clock))
        ~log_path:t.log_path ~store_path:t.store_path)
    in
    let _, after = Option.get (Authz_state.slack_owner (Z.snapshot reopened).state engine_name) in
    Alcotest.(check string) "same after replay" user (Slack_user_id.to_string after.slack_user_id))
;;

let a_person_links_their_slack_account () =
  with_installation (fun t ->
    let answer = came_back t (started t t.admin) in
    Alcotest.(check int) ("linked: " ^ answer.R.body) 200 (code answer);
    Alcotest.(check (list string)) "the admin's link" [ team ^ "/" ^ user ] (accounts t t.admin);
    Alcotest.(check (list string)) "the member has none" [] (accounts t t.member))
;;

(* A Slack account names one person, the one who linked it included: a
   second link of it is a 409 and writes nothing. *)
let an_account_linked_already_is_refused () =
  with_installation (fun t ->
    let linked = came_back t (started t t.admin) in
    Alcotest.(check int) "the first link" 200 (code linked);
    let by_another = came_back t (started t t.member) in
    Alcotest.(check int) "by another person" 409 (code by_another);
    let again = came_back t (started t t.admin) in
    Alcotest.(check int) "by the same person" 409 (code again);
    Alcotest.(check (list string)) "the admin keeps one link" [ team ^ "/" ^ user ] (accounts t t.admin);
    Alcotest.(check (list string)) "the member has none" [] (accounts t t.member);
    t.slack.slack_user <- "U0FIXTURE2";
    let other_account = came_back t (started t t.member) in
    Alcotest.(check int) "another account of the workspace" 200 (code other_account);
    Alcotest.(check (list string)) "the member's link" [ team ^ "/U0FIXTURE2" ] (accounts t t.member))
;;

(* A link started by one person does not complete in the browser of
   another, nor once the session that started it has ended. *)
let a_link_completes_only_for_the_session_that_started_it () =
  with_installation (fun t ->
    let in_another_browser =
      came_back
        ~session_cookie:(Q.One_cookie (Bs.Cookie.to_value t.member))
        t
        (started t t.admin)
    in
    Alcotest.(check int) "the browser of another person" 403 (code in_another_browser);
    let several =
      came_back
        ~session_cookie:Q.Several_cookies
        t
        (started t t.admin)
    in
    Alcotest.(check int) "several session cookies" 403 (code several);
    let back = started t t.admin in
    sign_out t t.admin;
    let signed_out = came_back t back in
    Alcotest.(check int) "the session ended" 401 (code signed_out);
    let again = session_for t.zone t.admin_id in
    Alcotest.(check (list string)) "nothing was linked" [] (accounts t again);
    (* Another live session of the same person in the browser is the same
       person. *)
    let same_person =
      came_back
        ~session_cookie:(Q.One_cookie (Bs.Cookie.to_value again))
        t
        (started t again)
    in
    Alcotest.(check int) "another session of the same person" 200 (code same_person);
    Alcotest.(check (list string)) "linked" [ team ^ "/" ^ user ] (accounts t again))
;;

(* The exchange with Slack takes up to three requests. A session that ends
   while they run writes no link. *)
let a_session_that_ends_during_the_exchange_writes_no_link () =
  with_installation (fun t ->
    let back = started t t.admin in
    let exchanged = ref false in
    t.slack.during_exchange
    <- (fun () ->
         exchanged := true;
         sign_out t t.admin);
    let answer = came_back t back in
    Alcotest.(check bool) "the code was exchanged" true !exchanged;
    Alcotest.(check int) ("the session ended: " ^ answer.R.body) 401 (code answer);
    let again = session_for t.zone t.admin_id in
    Alcotest.(check (list string)) "nothing was linked" [] (accounts t again))
;;

let skip_for_superuser () = if Unix.geteuid () = 0 then Alcotest.skip ()

(* A sign-out whose record cannot be appended: the log is read-only while
   the zone writes it. The zone opened again holds the block of the session
   (design 8.3), which stays open in the state, and the callback of a link
   that session started is refused. *)
let a_session_whose_revocation_is_pending_links_nothing () =
  skip_for_superuser ();
  with_installation (fun t ->
    let back = started t t.admin in
    Unix.chmod t.log_path 0o400;
    Fun.protect
      ~finally:(fun () -> Unix.chmod t.log_path 0o600)
      (fun () ->
        match Bs.sign_out t.zone ~user_id:t.admin_id (Bs.Cookie.session_id t.admin) with
        | Ok () -> Alcotest.fail "the read-only log took the record"
        | Error (_ : Authz_write.error) -> ());
    let zone =
      match
        Z.open_at_start
          ~changes:None
          ~now_ms:(fun () -> !(t.clock))
          ~log_path:t.log_path
          ~store_path:t.store_path
      with
      | Ok zone -> zone
      | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
    in
    let t = { t with zone; routes = { t.routes with S.login = { t.routes.S.login with R.zone } } } in
    let answer = came_back t back in
    Alcotest.(check int) ("the session is being revoked: " ^ answer.R.body) 401 (code answer);
    let again = session_for t.zone t.admin_id in
    Alcotest.(check (list string)) "nothing was linked" [] (accounts t again))
;;

let a_person_unlinks_only_their_own_link () =
  with_installation (fun t ->
    Alcotest.(check int) "linked" 200 (code (came_back t (started t t.admin)));
    let link_id =
      match links t t.admin with
      | [ (link_id, _, _) ] -> link_id
      | _ -> Alcotest.fail "not one link"
    in
    let body = Printf.sprintf {|{"link_id":"%s"}|} link_id in
    Alcotest.(check int) "by another person" 404 (code (S.unlink t.routes (request (Some t.member)) ~body));
    Alcotest.(check int)
      "with no CSRF token"
      403
      (code (S.unlink t.routes (request ~csrf:false (Some t.admin)) ~body));
    Alcotest.(check int) "kept" 1 (List.length (links t t.admin));
    Alcotest.(check int) "by its person" 204 (code (S.unlink t.routes (request (Some t.admin)) ~body));
    Alcotest.(check (list string)) "gone" [] (accounts t t.admin);
    Alcotest.(check int) "twice" 404 (code (S.unlink t.routes (request (Some t.admin)) ~body));
    (* The account can be linked again once it is unlinked. *)
    Alcotest.(check int) "linked again" 200 (code (came_back t (started t t.member)));
    Alcotest.(check (list string)) "the member's link" [ team ^ "/" ^ user ] (accounts t t.member))
;;

let refused_requests_write_nothing () =
  with_installation (fun t ->
    let check label answer expected = Alcotest.(check int) (label ^ ": " ^ answer.R.body) expected (code answer) in
    check "a start with no session" (S.start t.routes (request None) ~body:"{}") 401;
    check "a start with no CSRF token" (S.start t.routes (request ~csrf:false (Some t.admin)) ~body:"{}") 403;
    check "a list with no session" (S.list t.routes (read None)) 401;
    check "an unlink with no session" (S.unlink t.routes (request None) ~body:{|{"link_id":"x"}|}) 401;
    check "another member" (S.start t.routes (request (Some t.admin)) ~body:{|{"scope":"x"}|}) 400;
    check "an unlink of no id" (S.unlink t.routes (request (Some t.admin)) ~body:"{}") 400;
    check
      "a callback with no transaction"
      (S.callback t.routes ~transaction_cookie:None ~session_cookie:Q.No_cookie ~query:[ "state", "s"; "code", "c" ])
      401;
    let back = started t t.admin in
    let _, state, _ = back in
    check
      "a code and an error"
      (came_back t back ~query:[ "state", state; "code", "c"; "error", "access_denied" ])
      400;
    let ((_, refused_state, _) as refused) = started t t.admin in
    check
      "Slack refused the person"
      (came_back t refused ~query:[ "state", refused_state; "error", "access_denied" ])
      401;
    let _, other_state, _ = started t t.admin in
    check "another state" (came_back t back ~query:[ "state", other_state; "code", "c" ]) 401;
    t.slack.refuses <- true;
    check "Slack refused the code" (came_back t (started t t.admin)) 401;
    Alcotest.(check (list string)) "nothing was linked" [] (accounts t t.admin))
;;

(* Where a page of the callback sends the browser: the href of its one
   button. *)
let button_href (answer : R.answer) =
  let marker = {|class="button primary block" href="|} in
  let body = answer.R.body in
  let rec find i =
    if i + String.length marker > String.length body
    then Alcotest.failf "no button in %S" body
    else if String.equal (String.sub body i (String.length marker)) marker
    then i + String.length marker
    else find (i + 1)
  in
  let start = find 0 in
  String.sub body start (String.index_from body start '"' - start)
;;

let dashboard = "/dashboard#/account/slack"

(* A link started from the dashboard goes back to its Slack tab, linked or
   refused once its transaction opened; one started from the page goes back
   to the page. The return is a closed choice: any other value is a 400 that
   starts nothing, so no request names a place to go. *)
let a_link_returns_to_the_screen_it_started_from () =
  with_installation (fun t ->
    let check label answer ~status ~href =
      Alcotest.(check int) (label ^ ": " ^ answer.R.body) status (code answer);
      Alcotest.(check string) (label ^ ": the way back") href (button_href answer)
    in
    let from_dashboard = {|{"return":"dashboard"}|} in
    let ((_, _, url) as personal) = started ~body:from_dashboard t t.admin in
    Alcotest.(check (option string)) "account dashboard leaves workspace open" None
      (Uri.get_query_param url "team");
    check
      "linked from the dashboard"
      (came_back t personal)
      ~status:200
      ~href:dashboard;
    check
      "linked already, from the page"
      (came_back t (started t t.admin))
      ~status:409
      ~href:S.page_path;
    check
      "linked already, from the dashboard"
      (came_back t (started ~body:from_dashboard t t.admin))
      ~status:409
      ~href:dashboard;
    let ((_, declined_state, _) as declined) = started ~body:from_dashboard t t.member in
    check
      "declined at Slack, from the dashboard"
      (came_back t declined ~query:[ "state", declined_state; "error", "access_denied" ])
      ~status:401
      ~href:dashboard;
    let _, other_state, _ = started ~body:from_dashboard t t.member in
    check
      "a transaction that does not open names no screen"
      (came_back t (started ~body:from_dashboard t t.member) ~query:[ "state", other_state; "code", "c" ])
      ~status:401
      ~href:S.page_path;
    t.slack.slack_user <- "U0FIXTURE2";
    check "linked from the page" (came_back t (started t t.member)) ~status:200 ~href:S.page_path;
    List.iter
      (fun body ->
        let answer = S.start t.routes (request (Some t.member)) ~body in
        Alcotest.(check int) (body ^ ": " ^ answer.R.body) 400 (code answer);
        Alcotest.(check (option string))
          (body ^ ": no transaction")
          None
          (cookie_set ~name:Q.transaction_cookie answer))
      [ {|{"return":"page"}|}
      ; {|{"return":"Dashboard"}|}
      ; {|{"return":"/dashboard#/account/slack"}|}
      ; {|{"return":"https://evil.example/"}|}
      ; {|{"return":true}|}
      ; {|{"return":"dashboard","return":"dashboard"}|}
      ; {|{"return":"dashboard","scope":"x"}|}
      ; {|{"team":"T0FIXTURE1"}|}
      ];
    Alcotest.(check (list string)) "the member's link" [ team ^ "/U0FIXTURE2" ] (accounts t t.member))
;;

(* With no Slack client the page can still list and unlink, and nothing
   starts or completes. *)
let a_server_without_a_slack_client_starts_nothing () =
  with_installation ~configured:false (fun t ->
    Alcotest.(check int) "the start" 404 (code (S.start t.routes (request (Some t.admin)) ~body:"{}"));
    Alcotest.(check int)
      "the callback"
      404
      (code
         (S.callback
            t.routes
            ~transaction_cookie:(Some "x")
            ~session_cookie:Q.No_cookie
            ~query:[ "state", "s"; "code", "c" ]));
    let listed = S.list t.routes (read (Some t.admin)) in
    Alcotest.(check string)
      "nothing to connect"
      {|{"slack_links":[],"connect":false}|}
      (Yojson.Safe.to_string (Yojson.Safe.from_string listed.R.body)))
;;

(* ---- a one-time link code (RFC a-keeper-app-links-its-owners-slack-account, D2) ---- *)

let take_code ?(csrf = true) ?(body = "{}") t cookie = S.code t.routes (request ~csrf cookie) ~body

let taken t cookie =
  let answer = take_code t cookie in
  if code answer <> 200 then Alcotest.failf "no code was taken: %d %s" (code answer) answer.R.body;
  match Yojson.Safe.from_string answer.R.body with
  | `Assoc [ ("code", `String link_code); ("expires_at_ms", `Int expires_at_ms) ] -> link_code, expires_at_ms
  | other -> Alcotest.failf "not a code: %s" (Yojson.Safe.to_string other)
;;

(* What the Slack gateway does with a direct message that carries the code. *)
let sent_by t ~team_id ~user_id link_code =
  match
    Slack_account.Link_codes.redeem
      t.routes.S.codes
      ~now:(instant_of_ms !(t.clock))
      ~team_id:(get_ok (Slack_team_id.of_string team_id))
      ~slack_user_id:(get_ok (Slack_user_id.of_string user_id))
      link_code
  with
  | None -> false
  | Some { Slack_account.Link_codes.person; account } ->
    (match Authz_slack_link.link t.zone ~person ~draw:(fun () -> "link-by-code") account with
     | Ok (_ : Slack_link_id.t) -> true
     | Error error -> Alcotest.failf "the link was refused: %s" (Authz_write.error_to_string error))
;;

let a_code_links_the_sender_to_the_person_who_took_it () =
  with_installation ~configured:false (fun t ->
    let link_code, expires_at_ms = taken t (Some t.member) in
    Alcotest.(check int) "ten minutes from now" (!(t.clock) + 600_000) expires_at_ms;
    Alcotest.(check bool) "reserved link" true (Slack_account.Link_codes.is_link_code link_code);
    Alcotest.(check bool) "sent by the account to link" true
      (sent_by t ~team_id:"T0WORK1" ~user_id:"U0OWNER" link_code);
    Alcotest.(check (list string)) "the Member's link" [ "T0WORK1/U0OWNER" ] (accounts t t.member);
    Alcotest.(check (list string)) "the Admin has none" [] (accounts t t.admin);
    Alcotest.(check bool) "the same code again" false (sent_by t ~team_id:"T0WORK1" ~user_id:"U0OTHER" link_code))
;;

let a_new_code_ends_the_one_before () =
  with_installation (fun t ->
    let earlier, (_ : int) = taken t (Some t.member) in
    let later, (_ : int) = taken t (Some t.member) in
    Alcotest.(check bool) "the earlier" false (sent_by t ~team_id:"T0WORK1" ~user_id:"U0OWNER" earlier);
    Alcotest.(check bool) "the later" true (sent_by t ~team_id:"T0WORK1" ~user_id:"U0OWNER" later))
;;

let a_code_needs_a_session_its_token_and_an_empty_body () =
  with_installation (fun t ->
    Alcotest.(check int) "no session" 401 (code (take_code t None));
    Alcotest.(check bool) "no CSRF token" true (code (take_code ~csrf:false t (Some t.member)) >= 400);
    Alcotest.(check int)
      "a body that names a person"
      400
      (code (take_code ~body:{|{"person":"someone"}|} t (Some t.member)));
    Alcotest.(check int) "not JSON" 400 (code (take_code ~body:"code" t (Some t.member))))
;;

(* ---- a one-time owner code (user decision 2026-12-22) ---- *)

let owner_code ?(csrf = true) ?(body = {|{"keeper":"luna"}|}) t cookie =
  S.owner_code t.routes (request ~csrf cookie) ~body
;;

(* The server has no Slack client for the Keeper's app, so only a message to
   the app shows who its owner is. *)
let an_owner_code_registers_where_the_sign_in_cannot () =
  with_installation ~configured:false (fun t ->
    let engine_name = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator engine_name);
    let current = ref None in
    let t = { t with routes = { t.routes with S.installation = (fun _ -> !current) } } in
    let without_app = owner_code t (Some t.admin) in
    Alcotest.(check int) "no verified app" 503 (code without_app);
    Alcotest.(check string) "the same remedy as the sign-in" "slack_keeper_app_unavailable"
      Yojson.Safe.Util.(to_string (member "code" (Yojson.Safe.from_string without_app.R.body)));
    current := app "A1" "T0WORK1";
    Alcotest.(check int) "no session" 401 (code (owner_code t None));
    Alcotest.(check bool) "no CSRF token" true (code (owner_code ~csrf:false t (Some t.admin)) >= 400);
    Alcotest.(check int) "a person who does not manage the Keeper" 403 (code (owner_code t (Some t.member)));
    List.iter
      (fun body -> Alcotest.(check int) body 400 (code (owner_code ~body t (Some t.admin))))
      [ "{}"; "luna"; {|{"keeper":""}|}; {|{"keeper":"luna","person":"someone"}|} ];
    let taken_by ?until cookie =
      let answer = owner_code t (Some cookie) in
      match Yojson.Safe.from_string answer.R.body with
      | `Assoc [ ("code", `String text); ("expires_at_ms", `Int expires_at_ms) ] ->
        Alcotest.(check int) "when it ends"
          (Option.value until ~default:(!(t.clock) + 600_000)) expires_at_ms;
        text
      | other -> Alcotest.failf "not a code: %s" (Yojson.Safe.to_string other)
    in
    let owner_code_text = taken_by t.admin in
    Alcotest.(check bool) "reserved" true (Slack_account.Owner_codes.is_owner_code owner_code_text);
    let sent_to ?(through = "A1") ?(text = owner_code_text) engine_name =
      Slack_account.Owner_codes.redeem
        t.routes.S.owner_codes
        ~now:(instant_of_ms !(t.clock))
        ~engine_name
        ~app:(Option.get (app through "T0WORK1"))
        ~slack_user_id:(get_ok (Slack_user_id.of_string "U0OWNER"))
        text
    in
    let registered ?(installed = true) = function
      | None -> Alcotest.fail "the Keeper's own app did not read its code"
      | Some redeemed ->
        Slack_link_flow.register_by_code t.zone ~engine_name
          ~installation_matches:(Fun.const installed) ~draw redeemed
    in
    Alcotest.(check bool) "another Keeper's app does not read it" true
      (Option.is_none (sent_to (get_ok (Engine_name.of_string "sol"))));
    Alcotest.(check bool) "the app that takes its place does not either" true
      (Option.is_none (sent_to ~through:"A2" engine_name));
    let refused_for why result =
      match result with
      | Ok (_ : Slack_link_id.t) -> Alcotest.failf "registered: %s" why
      | Error error -> Alcotest.(check string) why why (Slack_link_flow.callback_error_to_string error)
    in
    refused_for "the verified Keeper app changed or is unavailable"
      (registered ~installed:false (sent_to engine_name));
    let left_behind = session_for t.zone t.admin_id in
    let text = taken_by left_behind in
    sign_out t left_behind;
    refused_for "the session that started the link has ended" (registered (sent_to ~text engine_name));
    let session_end = start_ms + Authz_session_state.lifetime_ms in
    t.clock := session_end - 60_000;
    let on_its_way = sent_to ~text:(taken_by ~until:session_end t.admin) engine_name in
    t.clock := session_end;
    refused_for "the session that started the link has expired" (registered on_its_way);
    Alcotest.(check bool) "no owner yet" true
      (Option.is_none (Authz_state.slack_owner (Z.snapshot t.zone).state engine_name));
    let (_ : Slack_link_id.t) =
      match registered (sent_to ~text:(taken_by (session_for t.zone t.admin_id)) engine_name) with
      | Ok link_id -> link_id
      | Error error -> Alcotest.fail (Slack_link_flow.callback_error_to_string error)
    in
    match Authz_state.slack_owner (Z.snapshot t.zone).state engine_name with
    | None -> Alcotest.fail "the Keeper has no owner"
    | Some (_, owner) ->
      Alcotest.(check bool) "for the manager who took it" true (User_id.equal owner.owner t.admin_id);
      Alcotest.(check string) "the account that sent the code" "T0WORK1/U0OWNER"
        (Slack_team_id.to_string owner.team_id ^ "/" ^ Slack_user_id.to_string owner.slack_user_id))
;;

let contains ~sub text =
  let n = String.length sub in
  let rec at i = i + n <= String.length text && (String.equal (String.sub text i n) sub || at (i + 1)) in
  at 0
;;

let callback_operation () =
  with_installation (fun t ->
    let keeper = get_ok (Engine_name.of_string "luna") in
    get_ok (Authz_keeper.register_operator t.zone ~author:Author.Local_operator keeper);
    let registration () = started ~body:{|{"keeper":"luna"}|} t t.admin in
    let settings = "/dashboard#/keepers/luna/config?section=connections" in
    let check_page ~status ~href ~heading answer =
      Alcotest.(check int) "callback status" status (code answer);
      Alcotest.(check string) "return to the starting screen" href (button_href answer);
      Alcotest.(check bool) "the heading names the operation" true
        (contains ~sub:("<h1>" ^ heading ^ "</h1>") answer.R.body)
    in
    let personal = came_back t (started ~body:{|{"return":"dashboard"}|} t t.admin) in
    check_page ~status:200 ~href:dashboard ~heading:"Slack 계정을 연결했어요" personal;
    Alcotest.(check bool) "a personal link does not register an owner" true
      (Option.is_none (Authz_state.slack_owner (Z.snapshot t.zone).state keeper));
    let ((cookie, state, _) as transaction) = registration () in
    let registered = came_back t transaction in
    check_page ~status:200 ~href:settings ~heading:"이 Keeper의 Slack 주인 등록을 확인했어요" registered;
    let owner, _ = Option.get (Authz_state.slack_owner (Z.snapshot t.zone).state keeper) in
    List.iter (fun sub ->
      Alcotest.(check bool) "private values stay out of the page" false
        (contains ~sub registered.R.body))
      [ cookie; state; "code-1"; Slack_link_id.to_string owner.link_id
      ; Authz_record.Hash.to_hex owner.owner_link ];
    t.slack.slack_user <- "U0FIXTURE2";
    let refused = came_back t (registration ()) in
    check_page ~status:403 ~href:settings
      ~heading:"이 Keeper의 Slack 주인 등록을 마치지 못했어요" refused;
    Alcotest.(check bool) "owner refusal does not report a failed personal link" false
      (contains ~sub:"Slack 계정을 연결할 수 없어요" refused.R.body);
    check_page ~status:401 ~href:S.page_path ~heading:"Slack 계정을 연결하지 못했어요"
      (came_back t (registration ()) ~query:[ "state", state; "code", "code-1" ]))
;;


(* The script's paths and members are format arguments, all strings, so an
   argument out of order compiles. The page itself is checked here. *)
let the_page_names_each_route_in_its_place () =
  let page = S.page ~nonce:(Csp_nonce.draw ()) in
  List.iter
    (fun expected -> Alcotest.(check bool) expected true (contains ~sub:expected page.R.body))
    [ {|post("/auth/slack/link/unlink", { link_id: link.link_id })|}
    ; {|fetch("/api/v1/auth/slack-links")|}
    ; {|post("/auth/slack/link/start", {})|}
    ; {|post("/auth/slack/link/code", {})|}
    ; {|const code = body["code"];|}
    ; {|const until = body["expires_at_ms"];|}
    ; "이 코드를 남에게 주지 마세요."
    ]
;;

let () =
  Alcotest.run
    "slack_link_routes"
    [ ( "link"
      , [ Alcotest.test_case "owner OAuth is bound to a verified app and workspace" `Quick owner_checks_the_installation
        ; Alcotest.test_case "the callback names the sealed operation" `Quick callback_operation
        ; Alcotest.test_case "owner OAuth in the Keeper app" `Quick owner_through_a_local_app
        ; Alcotest.test_case "no shared OAuth fallback for the owner" `Quick owner_login_requires_the_verified_app
        ; Alcotest.test_case "owner OAuth client choice is sealed" `Quick owner_login_cannot_change_clients
        ; Alcotest.test_case "owner OAuth rechecks the app at the write" `Quick owner_rechecks_before_writing
        ; Alcotest.test_case "logout before first owner record" `Quick
            (logout_before_link_write {|{"keeper":"luna"}|})
        ; Alcotest.test_case "logout before personal link record" `Quick
            (logout_before_link_write "{}")
        ; Alcotest.test_case "session expires before claiming a personal link" `Quick
            (expired_session_cannot_promote_an_existing_link ~when_expired:`Before_record)
        ; Alcotest.test_case "session expires after preparing the owner record" `Quick
            (expired_session_cannot_promote_an_existing_link ~when_expired:`Before_write)
        ; Alcotest.test_case "owner recovery after a workspace change" `Quick
            owner_recovery_preserves_the_original_workspace
        ; Alcotest.test_case "app changes retire invitations even after replay" `Quick
            a_registration_does_not_follow_the_app
        ; Alcotest.test_case "Keeper OAuth registration and replay" `Quick scoped_oauth_owns_only_the_requested_keeper
        ; Alcotest.test_case "a person links their Slack account" `Quick a_person_links_their_slack_account
        ; Alcotest.test_case "an account linked already is refused" `Quick an_account_linked_already_is_refused
        ; Alcotest.test_case
            "a link completes only for the session that started it"
            `Quick
            a_link_completes_only_for_the_session_that_started_it
        ; Alcotest.test_case
            "a session that ends during the exchange writes no link"
            `Quick
            a_session_that_ends_during_the_exchange_writes_no_link
        ; Alcotest.test_case
            "a session whose revocation is pending links nothing"
            `Quick
            a_session_whose_revocation_is_pending_links_nothing
        ; Alcotest.test_case "a person unlinks only their own link" `Quick a_person_unlinks_only_their_own_link
        ; Alcotest.test_case
            "a link returns to the screen it started from"
            `Quick
            a_link_returns_to_the_screen_it_started_from
        ] )
    ; ( "refused"
      , [ Alcotest.test_case "refused requests write nothing" `Quick refused_requests_write_nothing
        ; Alcotest.test_case
            "a server without a Slack client starts nothing"
            `Quick
            a_server_without_a_slack_client_starts_nothing
        ] )
    ; ( "code"
      , [ Alcotest.test_case
            "a code links the sender to the person who took it"
            `Quick
            a_code_links_the_sender_to_the_person_who_took_it
        ; Alcotest.test_case "a new code ends the one before" `Quick a_new_code_ends_the_one_before
        ; Alcotest.test_case
            "a code needs a session, its token and an empty body"
            `Quick
            a_code_needs_a_session_its_token_and_an_empty_body
        ; Alcotest.test_case
            "an owner code registers where the sign-in cannot"
            `Quick
            an_owner_code_registers_where_the_sign_in_cannot
        ; Alcotest.test_case
            "the page names each route in its place"
            `Quick
            the_page_names_each_route_in_its_place
        ] )
    ]
;;
