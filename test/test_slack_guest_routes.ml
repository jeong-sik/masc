(* The Slack guest routes against the writer zone on real files, judged as the
   server judges them (Server_login_http.slack_guest_routes): an installation
   with an Admin, a member, a Player, the Operator Keeper [luna] and the
   member's Person Keeper, whose browser sessions grant, list and revoke the
   Slack guests of a Keeper. No network. *)

module F = Masc_test_rbac_fixture
module Q = Authz_browser_request
module Bs = Authz_browser_session
module R = Login_routes
module G = Slack_guest_routes
module Http = Masc.Http_server_eio

let operator_keeper = "luna"
let person_keeper = "worker-keeper"

(* The list asks where the Keeper meets Slack, which reads the Slack binding
   store of the workspace: the fixture's base path is that workspace, as a
   server's is. *)
let with_routes f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    Masc_test_deps.with_workspace t.F.base_path (fun () ->
      F.create_person_keeper t ~owner:t.F.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
      f t (Server_login_http.slack_guest_routes ~base_path:t.F.base_path t.F.login_routes)))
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
let code (answer : R.answer) = R.status_code answer.R.status

let person_body ?(keeper = person_keeper) ?(user = "U0GUEST1") () =
  Printf.sprintf {|{"keeper":%S,"kind":"person","team_id":"T0TEAM1","slack_user_id":%S}|} keeper user
;;

let channel_body ?(keeper = person_keeper) ?(channel = "C0GENERAL") () =
  Printf.sprintf {|{"keeper":%S,"kind":"channel","team_id":"T0TEAM1","channel_id":%S}|} keeper channel
;;

(* Grants as the person of [cookie] and gives the id the route answered. *)
let granted routes cookie body =
  let answer = G.grant routes (request (Some cookie)) ~body in
  Alcotest.(check int) ("granted: " ^ answer.R.body) 200 (code answer);
  match Yojson.Safe.from_string answer.R.body with
  | `Assoc [ ("grant_id", `String grant_id) ] -> grant_id
  | _ -> Alcotest.failf "no grant id in %S" answer.R.body
;;

(* The grants of [keeper] as the person of [cookie] sees them, in order. *)
let listed routes cookie keeper =
  let answer = G.list routes (read (Some cookie)) ~query:[ "keeper", keeper ] in
  Alcotest.(check int) ("listed: " ^ answer.R.body) 200 (code answer);
  match Yojson.Safe.from_string answer.R.body with
  | `Assoc [ ("grants", `List grants); ("reach", (_ : Yojson.Safe.t)) ] ->
    List.map Yojson.Safe.to_string grants
  | _ -> Alcotest.failf "no list in %S" answer.R.body
;;

(* The reach of [keeper] as the person of [cookie] sees it in the list. *)
let listed_reach routes cookie keeper =
  let answer = G.list routes (read (Some cookie)) ~query:[ "keeper", keeper ] in
  Alcotest.(check int) ("listed: " ^ answer.R.body) 200 (code answer);
  match Yojson.Safe.from_string answer.R.body with
  | `Assoc [ ("grants", (_ : Yojson.Safe.t)); ("reach", reach) ] -> Yojson.Safe.to_string reach
  | _ -> Alcotest.failf "no reach in %S" answer.R.body
;;

let parsed of_string text =
  match of_string text with
  | Ok id -> id
  | Error error -> Alcotest.failf "%s does not parse: %s" text (Authz_id.error_to_string error)
;;

let person_entry ?(pending = false) ?name grant_id user =
  let display_name =
    match name with
    | Some name -> Printf.sprintf {|"display_name":"%s",|} name
    | None -> ""
  in
  Printf.sprintf
    {|{"grant_id":"%s","kind":"person","team_id":"T0TEAM1","slack_user_id":"%s",%s"revocation_pending":%b}|}
    grant_id
    user
    display_name
    pending
;;

let channel_entry ?(pending = false) grant_id channel =
  Printf.sprintf
    {|{"grant_id":"%s","kind":"channel","team_id":"T0TEAM1","channel_id":"%s","revocation_pending":%b}|}
    grant_id
    channel
    pending
;;

let in_id_order entries = List.map snd (List.sort (fun (a, _) (b, _) -> String.compare a b) entries)
let read_file path = In_channel.with_open_bin path In_channel.input_all

(* ---- the cases ---- *)

let the_owner_grants_lists_and_revokes () =
  with_routes (fun t routes ->
    let person = granted routes t.worker_session (person_body ()) in
    let channel = granted routes t.worker_session (channel_body ()) in
    Alcotest.(check (list string))
      "the grants of the Keeper"
      (in_id_order [ person, person_entry person "U0GUEST1"; channel, channel_entry channel "C0GENERAL" ])
      (listed routes t.worker_session person_keeper);
    Alcotest.(check string)
      "no Slack app reaches the Keeper"
      {|{"state":"not_reached"}|}
      (listed_reach routes t.worker_session person_keeper);
    let revoked =
      G.revoke routes (request (Some t.worker_session)) ~grant_id:person ~query:[ "keeper", person_keeper ]
    in
    Alcotest.(check int) ("revoked: " ^ revoked.R.body) 204 (code revoked);
    Alcotest.(check (list string))
      "the channel stays"
      [ channel_entry channel "C0GENERAL" ]
      (listed routes t.worker_session person_keeper);
    Alcotest.(check int)
      "revoked again"
      404
      (code (G.revoke routes (request (Some t.worker_session)) ~grant_id:person ~query:[ "keeper", person_keeper ]));
    let again = granted routes t.worker_session (person_body ()) in
    Alcotest.(check bool) "granted again under a new id" false (String.equal again person))
;;

let an_admin_grants_on_an_operator_keeper () =
  with_routes (fun t routes ->
    let channel = granted routes t.admin_session (channel_body ~keeper:operator_keeper ()) in
    Alcotest.(check (list string))
      "the grants of the Operator Keeper"
      [ channel_entry channel "C0GENERAL" ]
      (listed routes t.admin_session operator_keeper);
    Alcotest.(check int)
      "revoked by the Admin"
      204
      (code (G.revoke routes (request (Some t.admin_session)) ~grant_id:channel ~query:[ "keeper", operator_keeper ])))
;;

(* A Keeper the person may not change is a 403, whether it is there or not,
   and nothing is written. *)
let a_keeper_the_person_may_not_change_is_refused () =
  with_routes (fun t routes ->
    let operator_grant = granted routes t.admin_session (person_body ~keeper:operator_keeper ()) in
    let log = read_file t.log_path in
    let cases =
      [ "an Admin grants on another person's Keeper", G.grant routes (request (Some t.admin_session)) ~body:(person_body ())
      ; ( "a member grants on an Operator Keeper"
        , G.grant routes (request (Some t.worker_session)) ~body:(person_body ~keeper:operator_keeper ()) )
      ; ( "a Player grants on an Operator Keeper"
        , G.grant routes (request (Some t.player_session)) ~body:(person_body ~keeper:operator_keeper ()) )
      ; ( "a Keeper nobody made"
        , G.grant routes (request (Some t.admin_session)) ~body:(person_body ~keeper:"nowhere" ()) )
      ; ( "an Admin lists another person's Keeper"
        , G.list routes (read (Some t.admin_session)) ~query:[ "keeper", person_keeper ] )
      ; ( "a member lists an Operator Keeper"
        , G.list routes (read (Some t.worker_session)) ~query:[ "keeper", operator_keeper ] )
      ; ( "a member revokes on an Operator Keeper"
        , G.revoke
            routes
            (request (Some t.worker_session))
            ~grant_id:operator_grant ~query:[ "keeper", operator_keeper ] )
      ]
    in
    List.iter (fun (name, answer) -> Alcotest.(check int) (name ^ ": " ^ answer.R.body) 403 (code answer)) cases;
    Alcotest.(check bool) "the log is as it was" true (String.equal log (read_file t.log_path)))
;;

let a_guest_granted_twice_is_a_conflict () =
  with_routes (fun t routes ->
    let (_ : string) = granted routes t.worker_session (person_body ()) in
    let again = G.grant routes (request (Some t.worker_session)) ~body:(person_body ()) in
    Alcotest.(check int) ("the same person: " ^ again.R.body) 409 (code again);
    let other = granted routes t.worker_session (person_body ~user:"U0OTHER1" ()) in
    Alcotest.(check bool) "another person is granted" true (String.length other > 0))
;;

(* A grant of another Keeper is answered as one that is not there. *)
let a_grant_of_another_keeper_is_not_found () =
  with_routes (fun t routes ->
    let operator_grant = granted routes t.admin_session (person_body ~keeper:operator_keeper ()) in
    let (_ : string) = granted routes t.admin_session (person_body ~keeper:operator_keeper ~user:"U0OTHER1" ()) in
    let worker_grant = granted routes t.worker_session (person_body ()) in
    List.iter
      (fun (name, grant_id) ->
        let answer =
          G.revoke routes (request (Some t.worker_session)) ~grant_id ~query:[ "keeper", person_keeper ]
        in
        Alcotest.(check int) (name ^ ": " ^ answer.R.body) 404 (code answer))
      [ "a grant of the Operator Keeper", operator_grant; "a grant never made", "guest-never" ];
    Alcotest.(check int)
      "an Admin names their Keeper and the member's grant"
      404
      (code
         (G.revoke
            routes
            (request (Some t.admin_session))
            ~grant_id:worker_grant ~query:[ "keeper", operator_keeper ]));
    Alcotest.(check int)
      "both grants stay"
      2
      (List.length (listed routes t.admin_session operator_keeper)))
;;

(* A revocation whose record cannot be appended: the log is read-only while
   the zone writes it. The next start holds the block of the grant (design
   8.3), which stays live and is listed as pending, so its owner sees it and
   revokes it again from the list, which closes the block. *)
let a_held_grant_is_listed_as_pending () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_routes (fun t routes ->
    let person = granted routes t.worker_session (person_body ()) in
    let channel = granted routes t.worker_session (channel_body ()) in
    Unix.chmod t.log_path 0o400;
    let blocked =
      Fun.protect
        ~finally:(fun () -> Unix.chmod t.log_path 0o600)
        (fun () ->
          G.revoke routes (request (Some t.worker_session)) ~grant_id:person ~query:[ "keeper", person_keeper ])
    in
    Alcotest.(check int) ("the blocked revocation: " ^ blocked.R.body) 503 (code blocked);
    let zone =
      match
        Authz_zone.open_at_start
          ~changes:None
          ~now_ms:t.now_ms
          ~log_path:t.log_path
          ~store_path:t.store_path
      with
      | Ok zone -> zone
      | Error error -> Alcotest.failf "zone not reopened: %s" (Authz_zone.open_error_to_string error)
    in
    let routes =
      Server_login_http.slack_guest_routes ~base_path:t.base_path { t.login_routes with R.zone }
    in
    Alcotest.(check (list string))
      "the held grant is marked"
      (in_id_order
         [ person, person_entry ~pending:true person "U0GUEST1"; channel, channel_entry channel "C0GENERAL" ])
      (listed routes t.worker_session person_keeper);
    let again =
      G.revoke routes (request (Some t.worker_session)) ~grant_id:person ~query:[ "keeper", person_keeper ]
    in
    Alcotest.(check int) ("revoked again: " ^ again.R.body) 204 (code again);
    Alcotest.(check (list string))
      "the block is closed"
      [ channel_entry channel "C0GENERAL" ]
      (listed routes t.worker_session person_keeper))
;;

(* The path is opened before anyone is let in, so a Keeper whose path cannot
   be opened gets no guest and gives no code. *)
let nobody_is_let_in_while_the_path_is_shut () =
  with_routes (fun t routes ->
    let take_code routes cookie =
      G.code routes (request (Some cookie)) ~body:(Printf.sprintf {|{"keeper":%S}|} person_keeper)
    in
    let code_member (answer : R.answer) =
      match Yojson.Safe.from_string answer.R.body with
      | `Assoc members ->
        (match List.assoc_opt "code" members with
         | Some (`String code) -> Some code
         | Some (_ : Yojson.Safe.t) | None -> None)
      | (_ : Yojson.Safe.t) -> None
    in
    List.iter
      (fun (refusal, status, refusal_code) ->
        let shut = { routes with G.open_path = (fun ~author:_ _ -> Error refusal) } in
        List.iter
          (fun (what, (answer : R.answer)) ->
            Alcotest.(check int) (what ^ ": " ^ answer.R.body) status (code answer);
            Alcotest.(check (option string)) (what ^ " says which") refusal_code (code_member answer))
          [ "the grant", G.grant shut (request (Some t.F.worker_session)) ~body:(person_body ())
          ; "the code", take_code shut t.F.worker_session
          ])
      [ G.Not_the_granter, 403, None
      ; G.Patches_refused, 409, Some "guest_path_patches_refused"
      ; G.Patch_not_saved, 500, None
      ];
    Alcotest.(check (list string)) "nobody was let in" [] (listed routes t.F.worker_session person_keeper);
    let unasked =
      { routes with G.open_path = (fun ~author:_ _ -> Alcotest.fail "the path was opened") }
    in
    Alcotest.(check (list int))
      "a person who may not change the Keeper opens no path"
      [ 403; 403 ]
      [ code (G.grant unasked (request (Some t.F.player_session)) ~body:(person_body ()))
      ; code (take_code unasked t.F.player_session)
      ])
;;

let refused_requests_write_nothing () =
  with_routes (fun t routes ->
    let log = read_file t.log_path in
    let status name expected answer = Alcotest.(check int) (name ^ ": " ^ answer.R.body) expected (code answer) in
    status "a grant with no session" 401 (G.grant routes (request None) ~body:(person_body ()));
    status "a list with no session" 401 (G.list routes (read None) ~query:[ "keeper", person_keeper ]);
    status
      "a revocation with no session"
      401
      (G.revoke routes (request None) ~grant_id:"guest-1" ~query:[ "keeper", person_keeper ]);
    status
      "a grant without the CSRF token"
      403
      (G.grant routes (request ~csrf:false (Some t.worker_session)) ~body:(person_body ()));
    List.iter
      (fun body -> status body 400 (G.grant routes (request (Some t.worker_session)) ~body))
      [ "not json"
      ; "{}"
      ; {|{"keeper":"worker-keeper","kind":"person","team_id":"T0TEAM1"}|}
      ; {|{"kind":"person","keeper":"worker-keeper","team_id":"T0TEAM1","slack_user_id":"U0GUEST1"}|}
      ; {|{"keeper":"worker-keeper","kind":"person","team_id":"T0TEAM1","channel_id":"C0GENERAL"}|}
      ; {|{"keeper":"worker-keeper","kind":"channel","team_id":"T0TEAM1","slack_user_id":"U0GUEST1"}|}
      ; {|{"keeper":"worker-keeper","kind":"group","team_id":"T0TEAM1","slack_user_id":"U0GUEST1"}|}
      ; {|{"keeper":"worker-keeper","kind":"person","team_id":"t0team1","slack_user_id":"U0GUEST1"}|}
      ; {|{"keeper":"worker-keeper","kind":"channel","team_id":"T0TEAM1","channel_id":"#general"}|}
      ; {|{"keeper":"","kind":"person","team_id":"T0TEAM1","slack_user_id":"U0GUEST1"}|}
      ; {|{"keeper":"worker-keeper","kind":"person","team_id":"T0TEAM1","slack_user_id":1}|}
      ; {|{"keeper":"worker-keeper","kind":"person","team_id":"T0TEAM1","slack_user_id":"U0GUEST1","extra":"x"}|}
      ];
    List.iter
      (fun (name, grant_id, query) ->
        status name 400 (G.revoke routes (request (Some t.worker_session)) ~grant_id ~query))
      [ "no grant id", "", [ "keeper", person_keeper ]
      ; "a grant id with a slash", "guest-1/more", [ "keeper", person_keeper ]
      ; "a grant id that is a path segment", "..", [ "keeper", person_keeper ]
      ; "no query", "guest-1", []
      ; "an empty Keeper", "guest-1", [ "keeper", "" ]
      ; "another parameter", "guest-1", [ "keeper", person_keeper; "grant_id", "guest-2" ]
      ];
    List.iter
      (fun (name, query) -> status name 400 (G.list routes (read (Some t.worker_session)) ~query))
      [ "no query", []
      ; "two Keepers", [ "keeper", person_keeper; "keeper", person_keeper ]
      ; "another parameter", [ "keeper", person_keeper; "page", "2" ]
      ; "an empty Keeper", [ "keeper", "" ]
      ];
    Alcotest.(check bool) "the log is as it was" true (String.equal log (read_file t.log_path));
    Alcotest.(check (list string)) "no grant" [] (listed routes t.worker_session person_keeper))
;;

let method_name = function
  | `GET -> "GET"
  | `POST -> "POST"
  | `DELETE -> "DELETE"
  | `HEAD | `PUT | `CONNECT | `OPTIONS | `TRACE | `Other (_ : string) -> "another method"
;;

(* A code is taken by the person of the session, for a Keeper that person may
   change, and no cache keeps it. The gateway redeems it for that Keeper, with
   that person as the author of the grant. *)
let a_person_who_may_change_the_keeper_takes_a_code () =
  with_routes (fun t routes ->
    let taken cookie body = G.code routes (request (Some cookie)) ~body in
    let keeper_body keeper = Printf.sprintf {|{"keeper":%S}|} keeper in
    let answer = taken t.admin_session (keeper_body operator_keeper) in
    Alcotest.(check int) ("taken: " ^ answer.R.body) 200 (code answer);
    Alcotest.(check bool)
      "no cache keeps it"
      true
      (List.mem ("cache-control", "no-store") answer.R.headers);
    let guest_code =
      match Yojson.Safe.from_string answer.R.body with
      | `Assoc [ ("code", `String guest_code); ("expires_at_ms", `Int (_ : int)) ] -> guest_code
      | _ -> Alcotest.failf "no code in %S" answer.R.body
    in
    let engine_name =
      match Authz_types.Engine_name.of_string operator_keeper with
      | Ok engine_name -> engine_name
      | Error (_ : Authz_id.error) -> Alcotest.fail "not an engine name"
    in
    Alcotest.(check (option string))
      "the Admin's code of the Keeper"
      (Some (Authz_types.User_id.to_string t.admin_user_id))
      (Option.map
         Authz_types.User_id.to_string
         (Slack_guest_codes.redeem routes.G.codes ~now:(routes.G.login.R.now ()) ~engine_name guest_code));
    List.iter
      (fun (label, cookie, body, status) ->
        Alcotest.(check int) label status (code (taken cookie body)))
      [ "a member on an Operator Keeper", t.worker_session, keeper_body operator_keeper, 403
      ; "an Admin on another person's Keeper", t.admin_session, keeper_body person_keeper, 403
      ; "a Keeper nobody made", t.admin_session, keeper_body "nowhere", 403
      ; "a body that names more", t.admin_session, person_body ~keeper:operator_keeper (), 400
      ])
;;

(* The server registers the list, the grant and the revocation on one path
   and the guest code on another, each behind the browser session. *)
let the_route_table () =
  with_routes (fun (_ : F.t) routes ->
    let router = Server_login_http.add_slack_guest_routes routes (Http.Router.create ()) in
    let entries = Http.Router.routes router in
    Alcotest.(check (list string))
      "the paths"
      [ G.code_path; G.path; G.path; G.entry_prefix ]
      (List.sort String.compare (List.map (fun route -> route.Http.Router.path) entries));
    Alcotest.(check (list string))
      "the methods"
      [ "DELETE"; "GET"; "POST"; "POST" ]
      (List.sort
         String.compare
         (List.concat_map
            (fun route -> List.map method_name route.Http.Router.methods)
            entries));
    List.iter
      (fun route ->
        Alcotest.(check bool)
          (route.Http.Router.path ^ " authenticates through the browser session")
          true
          (route.Http.Router.access = Masc.Route_access.Self_authenticated Masc.Route_access.Browser_session))
      entries)
;;

(* The list says where the Keeper meets Slack, so the card picks a channel
   by name. It asks only for a Keeper the person may change. *)
let the_list_carries_the_reach_of_the_keeper () =
  with_routes (fun t routes ->
    let asked = ref [] in
    let reached =
      G.Reached
        { team_id = parsed Authz_types.Slack_team_id.of_string "T0TEAM1"
        ; channels =
            [ parsed Authz_types.Slack_channel_id.of_string "C0DEV", "dev"
            ; parsed Authz_types.Slack_channel_id.of_string "C0RANDOM", "random"
            ]
        }
    in
    let answering reach =
      { routes with
        G.reach =
          (fun engine_name ->
            asked := Authz_types.Engine_name.to_string engine_name :: !asked;
            reach)
      }
    in
    Alcotest.(check string)
      "reached"
      {|{"state":"reached","team_id":"T0TEAM1","channels":[{"channel_id":"C0DEV","name":"dev"},{"channel_id":"C0RANDOM","name":"random"}]}|}
      (listed_reach (answering reached) t.worker_session person_keeper);
    Alcotest.(check (list string)) "asked for the listed Keeper" [ person_keeper ] !asked;
    Alcotest.(check string)
      "not reached"
      {|{"state":"not_reached"}|}
      (listed_reach (answering G.Not_reached) t.worker_session person_keeper);
    Alcotest.(check string)
      "unreadable, with no reason that names a path of the server"
      {|{"state":"unreadable"}|}
      (listed_reach (answering G.Unreadable) t.worker_session person_keeper);
    asked := [];
    let refused =
      G.list (answering reached) (read (Some t.admin_session)) ~query:[ "keeper", person_keeper ]
    in
    Alcotest.(check int) ("refused: " ^ refused.R.body) 403 (code refused);
    Alcotest.(check (list string)) "not asked for a Keeper the person may not change" [] !asked)
;;

(* ---- the names of person guests (RFC
   a-slack-guest-speaks-in-the-keepers-chat-queue §3.5) ---- *)

let guest id : G.guest =
  { keeper_name = person_keeper
  ; grant_id = parsed Authz_types.Slack_guest_grant_id.of_string id
  ; user_id = "U0GUEST1"
  ; sender_team_id = "T0TEAM1"
  }
;;

let open_app ?(app_id = "AOWN") ?(team_id = "T0TEAM1") () =
  let keeper_name = person_keeper in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Slack_apps.Starting { bot_token = "xoxb-fixture" } ];
  Slack_apps.claim_keeper_hello ~keeper_name ~app_id:(Some app_id)
    ~bot:{ Slack_app.bot_user_id = "UOWNBOT"; team_id; bot_app_id = app_id
         ; bot_name = None; team_name = None }
  |> Result.get_ok
;;

let close_apps () = Slack_apps.set_keeper_apps ~folder_problems:[] []

let named ?(user_id = "U0GUEST1") ?(team_id = Some "T0TEAM1") display_name () =
  Ok { Slack_rest_client.user_id; name = None; real_name = None; display_name
     ; team_id; is_bot = Some false }
;;

let check_name_warnings keeper_name kinds f =
  let open Log.Ring in
  let since_seq = match recent ~limit:1 () with [] -> -1 | entry :: _ -> entry.seq in
  let value = f () in
  let warnings =
    recent ~since_seq ~module_filter:"Server" ~min_level:(Log.level_to_int Log.Warn)
      ~order:`Oldest_first ()
    |> List.map (fun entry ->
      Alcotest.(check bool) "warning" true (entry.level = Log.Warn);
      Alcotest.(check bool) "no request or response details" true (entry.details = `Null);
      entry.keeper_name, entry.message)
  in
  Alcotest.(check (list (pair (option string) string))) "only Keeper and error kind"
    (List.map (fun kind -> Some keeper_name, "Slack guest name unavailable error=" ^ kind) kinds)
    warnings;
  value
;;

let check_socket_lookups keeper_name lookup =
  let now = ref 0. and calls = ref 0 in
  let directory error =
    Slack_user_directory.create ~success_ttl_sec:100. ~failure_ttl_sec:5.
      ~now:(fun () -> !now)
      ~fetch:(fun ~user_id:_ -> incr calls; Error error) ()
  in
  let failed = directory (Slack_rest_client.refusal_of_code ~messages:[ "private" ] "missing_scope") in
  let twice () = lookup failed; lookup failed in
  check_name_warnings keeper_name [ "missing_scope" ] twice;
  Alcotest.(check int) "one call across messages" 1 !calls;
  now := 5.;
  check_name_warnings keeper_name [ "missing_scope" ] twice;
  Alcotest.(check int) "one retry when the failure expires" 2 !calls;
  List.iter (fun (kind, error) ->
    check_name_warnings keeper_name [ kind ] (fun () -> lookup (directory error)))
    [ "slack_api", Slack_rest_client.refusal_of_code "unknown private detail"
    ; "http_503", Slack_rest_client.Http_status { code = 503; body = "private response" }
    ; "timeout", Slack_rest_client.Network
        (Masc_http_client.Request_failed (Masc_http_client.Pool.Timed_out { after_seconds = 5. }))
    ; "other", Slack_rest_client.Other "private detail"
    ]
;;

let name_failures_leave_the_grant_live () =
  with_routes (fun t routes ->
    Fun.protect ~finally:close_apps @@ fun () ->
    open_app ();
    let users_info ~token:_ ~user_id:_ =
      Error (Slack_rest_client.refusal_of_code ~messages:[ "private" ] "missing_scope")
    in
    let base_path = t.F.base_path in
    let naming =
      { routes with G.learn_guest_name = Server_slack_guest_names.learn ~base_path ~users_info }
    in
    let grant_id =
      check_name_warnings person_keeper [ "missing_scope" ] (fun () ->
        granted naming t.F.worker_session (person_body ()))
    in
    let sender = guest grant_id in
    check_socket_lookups person_keeper (fun directory ->
      Alcotest.(check (option string)) "no name" None
        (Server_slack_guest_names.from_socket ~base_path ~team_id:"T0TEAM1"
           ~bot_token:"xoxb-fixture" ~authorize:(fun () -> true) ~directory:(Some directory)
           ~name:None sender));
    Alcotest.(check (list string)) "the invitation remains live"
      [ person_entry grant_id sender.user_id ] (listed routes t.F.worker_session person_keeper))
;;

let a_person_guest_is_listed_with_the_name_seen () =
  with_routes (fun t routes ->
    let seen = granted routes t.worker_session (person_body ()) in
    let unseen = granted routes t.worker_session (person_body ~user:"U0OTHER1" ()) in
    let channel = granted routes t.worker_session (channel_body ()) in
    Fun.protect ~finally:close_apps @@ fun () ->
    open_app ();
    Masc.Keeper_connector_names.remember ~base_dir:t.F.base_path
      ~connector:Channel_gate_slack_state.channel ~scope:Masc.Keeper_connector_names.Person
      ~id:"U0GUEST1" ~name:"Unrelated directory" ();
    let check_name label shown =
      Alcotest.(check (list string)) label
        (in_id_order [ seen, person_entry ?name:shown seen "U0GUEST1"
                     ; unseen, person_entry unseen "U0OTHER1"
                     ; channel, channel_entry channel "C0GENERAL" ])
        (listed routes t.worker_session person_keeper)
    in
    check_name "no name from another directory" None;
    List.iter
      (fun (label, kept, shown) ->
        Server_slack_guest_names.learn ~base_path:t.F.base_path
          ~users_info:(fun ~token:_ ~user_id:_ -> named (Some kept) ()) (guest seen);
        check_name label shown)
      [ "a name of which nothing shows", "\u{202E}", None
      ; "the name seen", "김손님", Some "김손님"
      ; "the newer name", "박손님", Some "박손님"
      ; "a name with a character that does not show", "이\u{202E}손님", Some "이손님"
      ];
    open_app ~app_id:"AOTHER" ();
    check_name "another app has no such name" None;
    open_app ~team_id:"T0OTHER" ();
    check_name "another workspace has no such name" None;
    open_app ();
    check_name "the same app can display its name again" (Some "이손님");
    Alcotest.(check (option string)) "another grant has no such name" None
      (Server_slack_guest_names.recall ~base_path:t.F.base_path (guest "new-grant")))
;;

(* Slack is asked for a person's name once, when the grant is already live. A
   channel has no such name, and a grant that was not written asks nothing. *)
let a_granted_person_s_name_is_asked_for_once () =
  with_routes (fun t routes ->
    let asked = ref [] in
    let naming =
      { routes with
        G.learn_guest_name =
          (fun (person : G.guest) ->
            asked :=
              Printf.sprintf
                "%s %s, %d live"
                person.keeper_name
                person.user_id
                (List.length (listed routes t.F.worker_session person_keeper))
              :: !asked;
            raise End_of_file)
      }
    in
    let (_ : string) = granted naming t.F.worker_session (person_body ()) in
    let (_ : string) = granted naming t.F.worker_session (channel_body ()) in
    List.iter
      (fun (label, cookie, status) ->
        Alcotest.(check int)
          label
          status
          (code (G.grant naming (request (Some cookie)) ~body:(person_body ()))))
      [ "the same person again", t.F.worker_session, 409
      ; "by a person who may not change the Keeper", t.F.admin_session, 403
      ];
    Alcotest.(check (list string)) "asked once" [ person_keeper ^ " U0GUEST1, 1 live" ] !asked)
;;

(* The name comes through the Keeper's own open app, and only an answer that
   holds one is kept. A call that raises is a name not learned too: the grant
   is already written, and the owner must not read that it failed. *)
let a_name_is_learned_through_the_keeper_s_own_app () =
  with_routes (fun t (_ : G.t) ->
    let guest = guest "guest-1" in
    let asked = ref [] in
    let learned answer =
      Server_slack_guest_names.learn ~base_path:t.F.base_path
        ~users_info:(fun ~token ~user_id -> asked := (token, user_id) :: !asked; answer ()) guest;
      Server_slack_guest_names.recall ~base_path:t.F.base_path guest
    in
    close_apps ();
    Alcotest.(check (option string)) "no app is open" None (learned (named (Some "김손님")));
    Alcotest.(check (list (pair string string))) "Slack is not asked" [] !asked;
    Fun.protect ~finally:close_apps @@ fun () ->
    open_app ();
    let answers =
      [ "Slack refuses", (fun () -> Error (Slack_rest_client.refusal_of_code "missing_scope"))
      ; "the connection is closed", (fun () -> raise End_of_file)
      ; "an answer with no name", named None
      ; "an answer without a sender team", named ~team_id:None (Some "unknown")
      ; "another user", named ~user_id:"UOTHER" (Some "other")
      ; "another user's workspace", named ~team_id:(Some "T0OTHER") (Some "other")
      ; "a replaced installation", (fun () -> open_app ~app_id:"ASWITCH" (); named (Some "late") ())
      ; "a workspace switch", (fun () -> open_app ~team_id:"T0OTHER" (); named (Some "late") ())
      ; "the app was removed", (fun () -> close_apps (); named (Some "late") ())
      ]
    in
    List.iter (fun (label, answer) ->
      open_app ();
      Alcotest.(check (option string)) label None (learned answer);
      open_app ();
      Alcotest.(check (option string)) "no late name even on return" None
        (Server_slack_guest_names.recall ~base_path:t.F.base_path guest))
      answers;
    open_app ~team_id:"T0RECEIVER" ();
    Alcotest.(check (option string)) "Slack Connect checks the writer's workspace" (Some "김손님")
      (learned (named (Some "김손님")));
    Alcotest.(check (list (pair string string))) "asked with the app's own token"
      (List.init (List.length answers + 1) (fun _ -> "xoxb-fixture", "U0GUEST1")) !asked;
    Alcotest.check_raises "cancellation propagates" (Eio.Cancel.Cancelled Exit)
      (fun () -> ignore (learned (fun () -> raise (Eio.Cancel.Cancelled Exit)))))
;;

let () =
  Alcotest.run
    "slack_guest_routes"
    [ ( "grants"
      , [ Alcotest.test_case "the owner grants, lists and revokes" `Quick the_owner_grants_lists_and_revokes
        ; Alcotest.test_case "an Admin on an Operator Keeper" `Quick an_admin_grants_on_an_operator_keeper
        ; Alcotest.test_case "a guest granted twice" `Quick a_guest_granted_twice_is_a_conflict
        ; Alcotest.test_case "a held grant is listed" `Quick a_held_grant_is_listed_as_pending
        ; Alcotest.test_case "the list carries the reach" `Quick the_list_carries_the_reach_of_the_keeper
        ] )
    ; ( "refused"
      , [ Alcotest.test_case
            "a Keeper the person may not change"
            `Quick
            a_keeper_the_person_may_not_change_is_refused
        ; Alcotest.test_case "a grant of another Keeper" `Quick a_grant_of_another_keeper_is_not_found
        ; Alcotest.test_case "nobody is let in while the path is shut" `Quick
            nobody_is_let_in_while_the_path_is_shut
        ; Alcotest.test_case "refused requests write nothing" `Quick refused_requests_write_nothing
        ] )
    ; ( "codes"
      , [ Alcotest.test_case "a person who may change the Keeper takes a code" `Quick
            a_person_who_may_change_the_keeper_takes_a_code
        ] )
    ; ( "names"
      , [ Alcotest.test_case "a person guest is listed with the name seen" `Quick
            a_person_guest_is_listed_with_the_name_seen
        ; Alcotest.test_case "failed name lookups leave the grant live" `Quick
            name_failures_leave_the_grant_live
        ; Alcotest.test_case "a granted person's name is asked for once" `Quick
            a_granted_person_s_name_is_asked_for_once
        ; Alcotest.test_case "a name is learned through the Keeper's own app" `Quick
            a_name_is_learned_through_the_keeper_s_own_app
        ] )
    ; "server", [ Alcotest.test_case "the route table" `Quick the_route_table ]
    ]
;;
