(* Browser sessions, scoped invitations and revocation against a real writer zone. *)
module F = Masc_test_rbac_fixture
module Q = Authz_browser_request
module Bs = Authz_browser_session
module R = Login_routes
module G = Slack_guest_routes
module Http = Masc.Http_server_eio

let operator_keeper = "luna"
let person_keeper = "worker-keeper"

let app id team =
  let team_id = Result.get_ok (Authz_types.Slack_team_id.of_string team) in
  Some { Oidc_login_transaction.Slack_link.app_id = id; team_id }
;;

let with_routes ?now_ms f =
  F.with_fixture_eio ?now_ms ~operator_keepers:[ operator_keeper ] (fun t ->
    Masc_test_deps.with_workspace t.F.base_path (fun () ->
      F.create_person_keeper t ~owner:t.F.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
      let routes =
        Server_login_http.slack_guest_routes ~base_path:t.F.base_path t.F.login_routes
          ~installation:(fun _ -> app "A1" "T0TEAM1") in
      f t routes))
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

let operator_body = Printf.sprintf {|{"keeper":%S}|} operator_keeper
let registered (t : F.t) =
  F.register_slack_owner ~app_id:"A1" t ~keeper:operator_keeper ~owner:t.admin_user_id ~team:"T0TEAM1" ~user:"UADMIN"
;;

let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

(* A guest whom a code of [owner], the registered owner of the Keeper, let in. *)
let let_in (t : F.t) ~keeper ~owner ~team_id ~slack_user_id id =
  let subject =
    Authz_slack_guest_event.By_code
      { owner_link = F.slack_owner_link t ~keeper; team_id; slack_user_id }
  in
  let engine_name = Result.get_ok (Authz_types.Engine_name.of_string keeper) in
  Authz_slack_guest.grant t.zone ~author:owner ~engine_name ~subject ~draw:(fun () -> id)
  |> Result.get_ok
  |> Authz_types.Slack_guest_grant_id.to_string
;;

let credentials (t : F.t) session = Login_credential_routes.list t.login_routes (read (Some session))

let slack_guests (answer : R.answer) =
  Yojson.Safe.Util.member "slack_guests" (Yojson.Safe.from_string answer.R.body)
;;

let only_the_registered_owner_issues_codes () =
  with_routes (fun t routes ->
    let issue cookie = G.code routes (request cookie) ~body:operator_body |> code in
    Alcotest.(check int) "requires a browser session" 401 (issue None);
    Alcotest.(check int) "registration is required" 403 (issue (Some t.admin_session));
    let owner = registered t in
    Alcotest.(check int) "a member has no right" 403 (issue (Some t.worker_session));
    Alcotest.(check int) "csrf is required" 403
      (code (G.code routes (request ~csrf:false (Some t.admin_session)) ~body:operator_body));
    Alcotest.(check int) "active" 200 (issue (Some t.admin_session));
    ignore (Result.get_ok (Authz_slack_link.unlink t.zone ~person:t.admin_user_id owner));
    Alcotest.(check int) "suspended" 403 (issue (Some t.admin_session)))
;;

let patch_failures_do_not_issue_codes () =
  with_routes (fun t routes ->
    let owner = Some t.admin_session in
    let issue routes session = G.code routes (request session) ~body:operator_body in
    let closed = { routes with G.open_path = (fun ~author:_ _ -> Alcotest.fail "unexpected path write") } in
    Alcotest.(check int) "registration precedes path creation" 403 (code (issue closed owner));
    ignore (registered t);
    Alcotest.(check int) "another account cannot create the path" 403
      (code (issue closed (Some t.worker_session)));
    let pending () =
      G.list routes (read owner) ~query:[ "keeper", operator_keeper ]
      |> fun answer -> Yojson.Safe.from_string answer.R.body
      |> Yojson.Safe.Util.member "invitations" |> Yojson.Safe.Util.to_list
    in
    List.iter (fun (refusal, status, reason) ->
      let open_path ~author engine =
        Alcotest.(check bool) "the owner opens the path" true
          (Authz_types.User_id.equal author t.admin_user_id);
        Alcotest.(check string) "the requested Keeper" operator_keeper
          (Authz_types.Engine_name.to_string engine);
        Error refusal
      in
      let answer = issue { routes with G.open_path } owner in
      Alcotest.(check int) "path refusal" status (code answer);
      let body = Yojson.Safe.from_string answer.R.body in
      Alcotest.(check (option string)) "typed path refusal" reason
        Yojson.Safe.Util.(member "code" body |> to_string_option);
      Alcotest.(check int) "no invitation was created" 0 (List.length (pending ())))
      [ G.Not_the_granter, 403, None
      ; G.Patches_refused, 409, Some "guest_path_patches_refused"
      ; G.Patch_not_saved, 500, Some "guest_path_patch_not_saved" ];
    let open_path ~author _ =
      ignore (F.register_slack_owner t ~app_id:"A2" ~keeper:operator_keeper ~owner:author
        ~team:"T0TEAM1" ~user:"UADMIN");
      ignore (registered t);
      Ok ()
    in
    Alcotest.(check int) "registration changed during the save" 503
      (code (issue { routes with G.open_path } owner));
    Alcotest.(check int) "the replacement app gets no invitation" 0 (List.length (pending ())))
;;

let installation_changes_allow_only_removal () =
  with_routes (fun t routes ->
    let open Authz_types in
    let engine_name = Result.get_ok (Engine_name.of_string operator_keeper) in
    ignore (registered t);
    let team_id = Result.get_ok (Slack_team_id.of_string "T0TEAM1") in
    let slack_user_id = Result.get_ok (Slack_user_id.of_string "U0GUEST") in
    let owner_link = F.slack_owner_link t ~keeper:operator_keeper in
    let subject = Authz_slack_guest_event.By_code { team_id; slack_user_id; owner_link } in
    let id = Result.get_ok (Authz_slack_guest.grant t.zone ~author:t.admin_user_id ~engine_name
      ~subject ~draw:(fun () -> "first-app")) in
    let cookie = Some t.admin_session and query = [ "keeper", operator_keeper ] in
    let issue routes = G.code routes (request cookie) ~body:operator_body in
    let json answer = Yojson.Safe.from_string answer.R.body in
    let open Yojson.Safe.Util in
    let invitation_id = json (issue routes) |> member "invitation_id" |> to_string in
    let check_limited state next =
      let routes = { routes with G.installation = (fun _ -> next)
                               ; guest_name = (fun _ -> Some "other app") } in
      let listed = G.list routes (read cookie) ~query |> json in
      Alcotest.(check string) "state" state (listed |> member "owner" |> member "state" |> to_string);
      Alcotest.(check bool) "no label from a different installation" true
        (listed |> member "grants" |> index 0 |> member "display_name" = `Null);
      Alcotest.(check int) "revoke remains possible" 1 (List.length (listed |> member "grants" |> to_list));
      Alcotest.(check int) "no new code" 503 (code (issue routes));
      routes
    in
    ignore (check_limited "workspace_changed" (app "A1" "T0TEAM2"));
    let changed = check_limited "app_changed" (app "A2" "T0TEAM1") in
    Alcotest.(check int) "withdraw after replacement" 204
      (code (G.withdraw changed (request cookie) ~invitation_id ~query));
    let missing = check_limited "disconnected" None in
    Alcotest.(check int) "revoke while disconnected" 204
      (code (G.revoke missing (request cookie) ~grant_id:(Slack_guest_grant_id.to_string id) ~query)))
;;

let list_and_revoke () =
  with_routes (fun t routes ->
    let open Authz_types in
    let engine_name = Result.get_ok (Engine_name.of_string operator_keeper) in
    ignore (registered t);
    let owner_link = F.slack_owner_link t ~keeper:operator_keeper in
    let team_id = Result.get_ok (Slack_team_id.of_string "T0TEAM1") in
    let slack_user_id = Result.get_ok (Slack_user_id.of_string "U0GUEST") in
    let grant subject id =
      Result.get_ok (Authz_slack_guest.grant t.zone ~author:t.admin_user_id ~engine_name ~subject
        ~draw:(fun () -> id))
    in
    let old_user = Result.get_ok (Slack_user_id.of_string "U0OLD") in
    ignore (grant (Person { team_id; slack_user_id }) "direct");
    let old_id = grant (Person { team_id; slack_user_id = old_user }) "old" in
    let id = grant (By_code { team_id; slack_user_id; owner_link }) "invited" in
    let query = [ "keeper", operator_keeper ] in
    let grants () =
      let answer = G.list routes (read (Some t.admin_session)) ~query in
      let open Yojson.Safe.Util in
      Yojson.Safe.from_string answer.R.body |> member "grants" |> to_list
      |> List.map (fun row -> member "grant_id" row |> to_string)
    in
    let revoke session =
      G.revoke routes (request (Some session)) ~grant_id:(Slack_guest_grant_id.to_string id) ~query |> code
    in
    let former routes =
      let open Yojson.Safe.Util in
      let body = Yojson.Safe.from_string (G.list routes (read (Some t.admin_session)) ~query).R.body in
      ( member "former_guest_count" body |> to_int
      , member "former_guests" body |> to_list |> List.map (fun row -> member "grant_id" row |> to_string) )
    in
    let former_check = Alcotest.(check (pair int (list string))) in
    former_check "someone invited again is not listed as former" (1, [ "old" ]) (former routes);
    let path_body state =
      let open Yojson.Safe.Util in
      let routes = { routes with G.path_state = (fun _ -> state) } in
      Yojson.Safe.from_string (G.list routes (read (Some t.admin_session)) ~query).R.body
      |> member "guest_path"
    in
    Alcotest.(check string) "the refused file is named"
      {|{"state":"unreadable","files":[{"patch":"slack-guests","reason":"invalid_schema"}]}|}
      (path_body (G.Path_unreadable [ { patch = "slack-guests"; reason = "invalid_schema" } ])
       |> Yojson.Safe.to_string);
    let open_path ?mention_list ~asks ~reviewed () =
      let body = path_body (G.Path_open { patch_id = "custom"; mention_list; asks; reviewed }) in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "the owner sees the request patch" "custom" (body |> member "patch_id" |> to_string);
      Alcotest.(check (option (list string))) "who needs no invitation"
        (Option.map (fun (list : G.mention_list) -> list.member_ids) mention_list)
        (body |> member "mention_list"
         |> to_option (fun list -> list |> member "members" |> to_list |> List.map to_string));
      Alcotest.(check bool) "reviewed" reviewed (body |> member "reviewed" |> to_bool);
      body |> member "asks"
    in
    Alcotest.(check (list string)) "the calls that wait for a person are named" [ "hands_off" ]
      (open_path ~mention_list:{ channel_ids = [ "C0CHAT" ]; member_ids = [ "U0PARTNER"; "W0BOT" ] }
         ~asks:(Asks [ Outside_text_laws.Hands_off ]) ~reviewed:true ()
       |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string);
    Alcotest.(check bool) "unread rules are not an empty list" true
      (open_path ~asks:Asks_unread ~reviewed:false () = `Null);
    Alcotest.(check int) "the owner takes a former guest off" 204
      (G.revoke routes (request (Some t.admin_session))
         ~grant_id:(Slack_guest_grant_id.to_string old_id) ~query |> code);
    former_check "none left but the replaced grant" (0, []) (former routes);
    Alcotest.(check (list string)) "only the invitation" [ "invited" ] (grants ());
    Alcotest.(check int) "other user" 403 (revoke t.worker_session);
    Alcotest.(check int) "owner" 204 (revoke t.admin_session);
    Alcotest.(check (list string)) "revoked" [] (grants ());
    former_check "a removed guest does not come back as someone to invite" (0, []) (former routes);
    Alcotest.(check int) "already revoked" 404 (revoke t.admin_session))
;;

(* The Admin who registered the app may be away. Another Admin reads that a
   guest is let in, by whom and since when, and ends it. Who the guest is in
   Slack stays with the registered owner. *)
let another_admin_sees_and_ends_a_guest () =
  let clock = ref F.default_now_ms in
  with_routes ~now_ms:(fun () -> !clock) (fun t routes ->
    let open Authz_types in
    let (_ : Slack_link_id.t) = registered t in
    let team_id = Result.get_ok (Slack_team_id.of_string "TOUTSIDE") in
    let slack_user_id = Result.get_ok (Slack_user_id.of_string "UOUTSIDER") in
    let a_second_ms = 1_000 in
    let let_in_at_ms = F.default_now_ms + a_second_ms in
    clock := let_in_at_ms;
    let grant_id =
      let_in t ~keeper:operator_keeper ~owner:t.admin_user_id ~team_id ~slack_user_id "let-in"
    in
    clock := let_in_at_ms + a_second_ms;
    let the_next_message_is_taken () =
      let engine_name = Result.get_ok (Engine_name.of_string operator_keeper) in
      let trusted = Result.get_ok (Authz_zone.read t.zone) in
      Result.is_ok (Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id)
    in
    let query = [ "keeper", operator_keeper ] in
    let ends asked = code (G.revoke routes asked ~grant_id ~query) in
    let other = t.worker_session in
    Alcotest.(check int) "a Member" 403 (ends (request (Some other)));
    Alcotest.(check int) "a token alone" 401 (ends { (request None) with Q.bearer = true });
    Alcotest.(check bool) "the guest is let in" true (the_next_message_is_taken ());
    let (_ : Authz_zone.committed) = Result.get_ok (F.grant_worker_admin t) in
    let everybodys = credentials t other in
    Alcotest.check
      json
      "by whom, and since when"
      (`List
        [ `Assoc
            [ "grant_id", `String grant_id
            ; "keeper", `String operator_keeper
            ; "let_in_by", `String (User_id.to_string t.admin_user_id)
            ; "let_in_at_ms", `Int let_in_at_ms
            ; "status", `String "open"
            ]
        ])
      (slack_guests everybodys);
    let listed state session =
      let routes = { routes with G.path_state = (fun _ -> state) } in
      G.list routes (read (Some session)) ~query
    in
    let of_the_keeper = listed (G.Path_open
        { patch_id = "reviewed"; mention_list = None; asks = G.Asks []; reviewed = true }) in
    let field response name = Yojson.Safe.Util.member name (Yojson.Safe.from_string response.R.body) in
    let other_view = of_the_keeper other in
    Alcotest.check json "another operator can navigate to the request patch"
      (`String "reviewed") (field other_view "editor_patch_id");
    Alcotest.check json "no invitation path details for another account"
      `Null (field other_view "guest_path");
    Alcotest.check json "no stale target when that path is not active"
      `Null (field (listed (G.Path_off { patch_id = "reviewed" }) other) "editor_patch_id");
    Alcotest.check json "owners navigate using their full guest path"
      `Null (field (of_the_keeper t.admin_session) "editor_patch_id");
    Alcotest.(check int) "the owner reads since when" let_in_at_ms
      Yojson.Safe.Util.(field (of_the_keeper t.admin_session) "grants" |> index 0
                        |> member "let_in_at_ms" |> to_int);
    let answers = [ of_the_keeper t.admin_session; of_the_keeper other; everybodys ] in
    List.iter
      (fun slack_id ->
        Alcotest.(check (list bool))
          ("only the registered owner reads " ^ slack_id)
          [ true; false; false ]
          (List.map
             (fun (answer : R.answer) -> Astring.String.is_infix ~affix:slack_id answer.R.body)
             answers))
      [ "TOUTSIDE"; "UOUTSIDER" ];
    Alcotest.(check int) "another Admin" 204 (ends (request (Some other)));
    Alcotest.(check bool) "the guest is let in no more" false (the_next_message_is_taken ());
    Alcotest.check json "nobody is left" (`List []) (slack_guests (credentials t other)))
;;

(* The guests of a person's Keeper are its owner's: an Admin reads how many
   there are, and ends none of them. *)
let the_guests_of_a_persons_keeper_stay_with_its_owner () =
  with_routes (fun t routes ->
    let open Authz_types in
    let owner = t.worker_user_id in
    let (_ : Slack_link_id.t) =
      F.register_slack_owner t ~app_id:"A2" ~keeper:person_keeper ~owner ~team:"T0TEAM1"
        ~user:"UWORKER"
    in
    let team_id = Result.get_ok (Slack_team_id.of_string "T0TEAM1") in
    let slack_user_id = Result.get_ok (Slack_user_id.of_string "U0GUEST") in
    let grant_id = let_in t ~keeper:person_keeper ~owner ~team_id ~slack_user_id "theirs" in
    let an_admin_reads () = slack_guests (credentials t t.admin_session) in
    Alcotest.check
      json
      "how many"
      (`List
        [ `Assoc
            [ "keeper", `String person_keeper
            ; "owner", `String (User_id.to_string owner)
            ; "guests", `Int 1
            ]
        ])
      (an_admin_reads ());
    let ends session ~keeper =
      code (G.revoke routes (request (Some session)) ~grant_id ~query:[ "keeper", keeper ])
    in
    Alcotest.(check int) "an Admin" 403 (ends t.admin_session ~keeper:person_keeper);
    Alcotest.(check int)
      "as if it were of the Admins' Keeper"
      404
      (ends t.admin_session ~keeper:operator_keeper);
    Alcotest.(check int) "the owner" 204 (ends t.worker_session ~keeper:person_keeper);
    Alcotest.check json "nobody is left" (`List []) (an_admin_reads ()))
;;

(* The log turns read-only once the named grant is off, so only the write of
   the older grant fails. *)
let a_half_done_removal_says_so () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_routes (fun t routes ->
    let open Authz_types in
    let engine_name = Result.get_ok (Engine_name.of_string operator_keeper) in
    ignore (registered t);
    let owner_link = F.slack_owner_link t ~keeper:operator_keeper in
    let team_id = Result.get_ok (Slack_team_id.of_string "T0TEAM1") in
    let slack_user_id = Result.get_ok (Slack_user_id.of_string "U0GUEST") in
    let grant subject id =
      Result.get_ok (Authz_slack_guest.grant t.zone ~author:t.admin_user_id ~engine_name ~subject
        ~draw:(fun () -> id))
    in
    let older = grant (Person { team_id; slack_user_id }) "older" in
    let named = grant (By_code { team_id; slack_user_id; owner_link }) "invited" in
    let unsubscribe =
      Authz_zone.subscribe (fun (_ : Authz_zone.publication) -> Unix.chmod t.log_path 0o400)
    in
    let answer =
      Fun.protect
        ~finally:(fun () -> unsubscribe (); Unix.chmod t.log_path 0o600)
        (fun () ->
          G.revoke routes (request (Some t.admin_session))
            ~grant_id:(Slack_guest_grant_id.to_string named) ~query:[ "keeper", operator_keeper ])
    in
    Alcotest.(check int) "the older grant was not written" 503 (code answer);
    Alcotest.(check string) "and the answer says which part is left" "slack_guest_older_grants_left"
      Yojson.Safe.Util.(Yojson.Safe.from_string answer.R.body |> member "code" |> to_string);
    let guests = (Authz_zone.snapshot t.zone).Authz_zone.state.Authz_state.slack_guests in
    let held id = Option.is_some (Authz_slack_guest_state.find guests id) in
    Alcotest.(check (pair bool bool)) "the named grant is off and the older one stays"
      (false, true) (held named, held older))
;;

let before_registration_only_the_number_is_told () =
  with_routes (fun t routes ->
    let open Authz_types in
    let engine_name = Result.get_ok (Engine_name.of_string operator_keeper) in
    let team_id = Result.get_ok (Slack_team_id.of_string "T0TEAM1") in
    let slack_user_id = Result.get_ok (Slack_user_id.of_string "U0OLD") in
    ignore (Result.get_ok (Authz_slack_guest.grant t.zone ~author:t.admin_user_id ~engine_name
      ~subject:(Person { team_id; slack_user_id }) ~draw:(fun () -> "old")));
    let answer = G.list routes (read (Some t.admin_session)) ~query:[ "keeper", operator_keeper ] in
    let body = Yojson.Safe.from_string answer.R.body in
    let open Yojson.Safe.Util in
    Alcotest.(check int) "how many" 1 (member "former_guest_count" body |> to_int);
    Alcotest.(check bool) "but not who" true (member "former_guests" body = `Null))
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

let names_follow_only_the_current_invitation () =
  with_routes (fun t routes ->
    let open Authz_types in
    ignore (registered t);
    let engine_name = Result.get_ok (Engine_name.of_string operator_keeper) in
    let team_id = Result.get_ok (Slack_team_id.of_string "TREMOTE") in
    let slack_user_id = Result.get_ok (Slack_user_id.of_string "UVISITOR") in
    let owner_link = F.slack_owner_link t ~keeper:operator_keeper in
    let grant label =
      Result.get_ok (Authz_slack_guest.grant t.zone ~author:t.admin_user_id ~engine_name
        ~subject:(By_code { team_id; slack_user_id; owner_link }) ~draw:(fun () -> label))
    in
    let grant_id = grant "first-invitation" in
    let guest : G.guest =
      { keeper_name = operator_keeper; grant_id; sender_team_id = "TREMOTE"; user_id = "UVISITOR" }
    in
    let list_name () =
      let answer = G.list routes (read (Some t.admin_session)) ~query:[ "keeper", operator_keeper ] in
      let open Yojson.Safe.Util in
      let row = Yojson.Safe.from_string answer.R.body |> member "grants" |> index 0 in
      Alcotest.(check string) "writer identity" "UVISITOR" (row |> member "slack_user_id" |> to_string);
      row |> member "display_name" |> to_string_option
    in
    let previous = Env_config_slack.connector_state () in
    Fun.protect ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous) @@ fun () ->
    Env_config_slack.configure_connector Env_config_slack.Enabled;
    let bot_token = "fixture" in
    let install bot_app_id team_id =
      Slack_apps.set_keeper_apps ~folder_problems:[]
        [ operator_keeper, Slack_apps.Starting { bot_token } ];
      Slack_apps.claim_keeper_hello ~keeper_name:operator_keeper ~app_id:(Some bot_app_id)
        ~bot:{ Slack_app.bot_user_id = "UBOT"; team_id; bot_app_id; bot_name = None; team_name = None }
      |> Result.get_ok
    in
    install "A1" "T0TEAM1";
    let lookup ?(user_id = "UVISITOR") ?(team_id = Some "TREMOTE") ?(authorize = fun () -> true) f =
      let directory =
        Slack_user_directory.create ~success_ttl_sec:1. ~failure_ttl_sec:1. ~now:(fun () -> 0.)
          ~fetch:(fun ~user_id:_ ->
            f ();
            Ok { Slack_rest_client.user_id; name = None; real_name = None
               ; display_name = Some "김손님"; team_id; is_bot = Some false; profile_bot_id = None }) ()
      in
      Server_slack_guest_names.learn ~base_path:t.F.base_path ~team_id:"T0TEAM1"
        ~bot_token ~authorize ~directory:(Some directory) guest
    in
    let none label = Alcotest.(check (option string)) label None (list_name ()) in
    check_socket_lookups operator_keeper (fun directory ->
      Server_slack_guest_names.learn ~base_path:t.F.base_path ~team_id:"T0TEAM1"
        ~bot_token ~authorize:(fun () -> true) ~directory:(Some directory) guest);
    none "failed name lookups leave the invitation live";
    lookup ~user_id:"UOTHER" ignore;
    none "wrong user";
    lookup ~team_id:(Some "T0TEAM1") ignore;
    none "installation team does not replace sender team";
    lookup ~team_id:None ignore;
    none "unverified workspace";
    lookup (fun () -> raise End_of_file);
    none "lookup disconnected";
    let active = ref true in
    lookup ~authorize:(fun () -> !active) (fun () -> active := false);
    none "permission ended during lookup";
    lookup (fun () -> install "A2" "T0TEAM1");
    install "A1" "T0TEAM1";
    none "app replaced during lookup";
    lookup (fun () -> install "A1" "TOTHER");
    install "A1" "T0TEAM1";
    none "workspace changed during lookup";
    Alcotest.check_raises "cancellation propagates" (Eio.Cancel.Cancelled Exit)
      (fun () -> lookup (fun () -> raise (Eio.Cancel.Cancelled Exit)));
    lookup ignore;
    Alcotest.(check (option string)) "invited visitor" (Some "김손님") (list_name ());
    Result.get_ok (Authz_slack_guest.revoke t.zone ~author:t.admin_user_id grant_id);
    ignore (grant "new-invitation");
    none "a new invitation has no old name")
;;

(* The owner reads who each account on the card is. Slack is asked once for an
   account that stands in two places, and nobody else reads any of it. *)
let the_owner_reads_who_everyone_on_the_card_is () =
  with_routes (fun t routes ->
    let open Authz_types in
    ignore (registered t);
    let engine_name = Result.get_ok (Engine_name.of_string operator_keeper) in
    let team_id = Result.get_ok (Slack_team_id.of_string "TPARTNER") in
    let user id = Result.get_ok (Slack_user_id.of_string id) in
    let grant subject label =
      ignore (Result.get_ok (Authz_slack_guest.grant t.zone ~author:t.admin_user_id ~engine_name
        ~subject ~draw:(fun () -> label)))
    in
    grant (Person { team_id; slack_user_id = user "UFORMER" }) "former";
    let owner_link = F.slack_owner_link t ~keeper:operator_keeper in
    grant (By_code { team_id; slack_user_id = user "UGUEST"; owner_link }) "guest";
    grant (By_code { team_id; slack_user_id = user "UELSEWHERE"; owner_link }) "elsewhere";
    let asked = ref [] in
    let profile (user_id, team_id) =
      { G.user_id; team_id = Some team_id; display_name = Some ("name of " ^ user_id)
      ; real_name = None; handle = Some "handle"; bot = String.equal user_id "WBOT" }
    in
    let routes =
      { routes with
        G.path_state = (fun _ ->
          G.Path_open
            { patch_id = "guests"; asks = G.Asks []; reviewed = false
            ; mention_list = Some { channel_ids = [ "C0CHAT" ]; member_ids = [ "UGUEST"; "WBOT" ] } })
      ; profiles = (fun _ ~user_ids ->
          asked := user_ids :: !asked;
          (* Slack knows no former guest here, and calls one id someone else's. *)
          List.map profile
            [ "UADMIN", "T0TEAM1"; "UGUEST", "TPARTNER"; "UELSEWHERE", "TOTHER"; "WBOT", "TPARTNER" ])
      }
    in
    let read_by ?(routes = routes) session =
      G.profiles routes (read (Some session)) ~query:[ "keeper", operator_keeper ]
    in
    let named answer =
      let open Yojson.Safe.Util in
      Yojson.Safe.from_string answer.R.body |> member "profiles" |> to_list
      |> List.map (fun row -> member "slack_user_id" row |> to_string, member "bot" row |> to_bool)
    in
    Alcotest.(check (list (pair string bool))) "an account of another workspace stays unnamed"
      [ "UADMIN", false; "UGUEST", false; "WBOT", true ]
      (named (read_by t.admin_session));
    Alcotest.(check (list (list string))) "each account once"
      [ [ "UADMIN"; "UELSEWHERE"; "UFORMER"; "UGUEST"; "WBOT" ] ] !asked;
    ignore (Result.get_ok (F.grant_worker_admin t));
    Alcotest.(check int) "another Admin" 403 (code (read_by t.worker_session));
    let replaced = { routes with G.installation = (fun _ -> app "A2" "T0TEAM1") } in
    Alcotest.(check (list (pair string bool))) "another app describes nobody" []
      (named (read_by ~routes:replaced t.admin_session));
    Alcotest.(check int) "and neither of them asks Slack" 1 (List.length !asked);
    let installed = ref (app "A1" "T0TEAM1") in
    let replaced_during_the_calls =
      { routes with
        G.installation = (fun _ -> !installed)
      ; profiles =
          (fun engine ~user_ids ->
            installed := app "A2" "T0TEAM1";
            routes.G.profiles engine ~user_ids)
      }
    in
    Alcotest.(check (list (pair string bool))) "nor does one that came during the calls" []
      (named (read_by ~routes:replaced_during_the_calls t.admin_session)))
;;

(* The operator's patch can wire a person's Keeper as well. Its list lets
   nobody mention that Keeper, and its owner does not read whom it names. *)
let the_operators_list_is_not_read_through_a_persons_keeper () =
  with_routes (fun t routes ->
    let (_ : Authz_types.Slack_link_id.t) =
      F.register_slack_owner t ~app_id:"A1" ~keeper:person_keeper ~owner:t.worker_user_id
        ~team:"T0TEAM1" ~user:"UWORKER"
    in
    let asked = ref [] in
    let routes =
      { routes with
        G.path_state = (fun _ ->
          G.Path_open
            { patch_id = "guests"; asks = G.Asks []; reviewed = false
            ; mention_list = Some { channel_ids = [ "C0CHAT" ]; member_ids = [ "UCOLLEAGUE" ] } })
      ; profiles = (fun _ ~user_ids -> asked := user_ids; [])
      }
    in
    let query = [ "keeper", person_keeper ] in
    let read ask = ask routes (read (Some t.worker_session)) ~query in
    let open Yojson.Safe.Util in
    let path = Yojson.Safe.from_string (read G.list).R.body |> member "guest_path" in
    Alcotest.(check string) "the path is open" "open" (path |> member "state" |> to_string);
    Alcotest.(check bool) "without the list" true (member "mention_list" path = `Null);
    Alcotest.(check int) "the owner reads names" 200 (code (read G.profiles));
    Alcotest.(check (list string)) "of the accounts shown" [ "UWORKER" ] !asked)
;;

(* A refused account leaves the others named, and a card opened again soon
   costs Slack no call. *)
let slack_names_the_accounts_of_the_open_app () =
  with_routes (fun _ _ ->
    let previous = Env_config_slack.connector_state () in
    Fun.protect ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous) @@ fun () ->
    Env_config_slack.configure_connector Env_config_slack.Enabled;
    let install bot_token =
      Slack_apps.set_keeper_apps ~folder_problems:[]
        [ operator_keeper, Slack_apps.Starting { bot_token } ];
      Slack_apps.claim_keeper_hello ~keeper_name:operator_keeper ~app_id:(Some "A1")
        ~bot:{ Slack_app.bot_user_id = "UBOT"; team_id = "T0TEAM1"; bot_app_id = "A1"
             ; bot_name = None; team_name = None }
      |> Result.get_ok
    in
    let calls = ref [] in
    let during = ref ignore in
    let read =
      Server_slack_guest_names.profiles ~users_info:(fun ~bot_token ~user_id ->
        calls := (bot_token, user_id) :: !calls;
        !during ();
        if String.equal user_id "UGONE"
        then Error (Slack_rest_client.refusal_of_code "user_not_found")
        else if String.equal bot_token "narrow"
        then Error (Slack_rest_client.refusal_of_code "missing_scope")
        else
          Ok { Slack_rest_client.user_id; name = Some "partner"; real_name = Some "Kim Partner"
             ; display_name = Some "partner\n"; team_id = Some "TPARTNER"; is_bot = None; profile_bot_id = None })
    in
    let shown user_ids =
      List.map
        (fun (p : G.profile) ->
          p.user_id, List.filter_map Fun.id [ p.display_name; p.real_name; p.handle ])
        (read ~keeper_name:operator_keeper ~user_ids)
    in
    let check_names = Alcotest.(check (list (pair string (list string)))) in
    let partner = [ "UPARTNER", [ "partner"; "Kim Partner"; "partner" ] ] in
    check_names "no open app" [] (shown [ "UPARTNER" ]);
    install "first";
    check_name_warnings operator_keeper [ "slack_api" ] (fun () ->
      check_names "the unknown one alone is missing" partner
        (shown [ "UGONE"; "UPARTNER" ]));
    check_names "again" partner (shown [ "UGONE"; "UPARTNER" ]);
    Alcotest.(check int) "both answers were remembered" 2 (List.length !calls);
    install "narrow";
    calls := [];
    check_name_warnings operator_keeper [ "missing_scope" ] (fun () ->
      check_names "an app that may not read names" [] (shown [ "U0A"; "U0B"; "U0C" ]));
    Alcotest.(check int) "is refused once, not for each account" 1 (List.length !calls);
    install "second";
    during := (fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []);
    check_names "the app was removed during the call" [] (shown [ "UPARTNER" ]);
    Alcotest.(check (pair string string)) "a new token asks for itself" ("second", "UPARTNER")
      (List.hd !calls))
;;

let a_code_comes_with_the_name_of_the_open_app () =
  with_routes (fun t routes ->
    ignore (registered t);
    let app_name () =
      let answer = G.code routes (request (Some t.admin_session)) ~body:operator_body in
      Alcotest.(check int) "issued" 200 (code answer);
      let open Yojson.Safe.Util in
      Yojson.Safe.from_string answer.R.body |> member "app_name" |> to_string_option
    in
    let previous = Env_config_slack.connector_state () in
    Fun.protect ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous) @@ fun () ->
    Env_config_slack.configure_connector Env_config_slack.Enabled;
    let install bot_name =
      Slack_apps.set_keeper_apps ~folder_problems:[]
        [ operator_keeper, Slack_apps.Starting { bot_token = "fixture" } ];
      Slack_apps.claim_keeper_hello ~keeper_name:operator_keeper ~app_id:(Some "A1")
        ~bot:{ Slack_app.bot_user_id = "UBOT"; team_id = "T0TEAM1"; bot_app_id = "A1"; bot_name
             ; team_name = None }
      |> Result.get_ok
    in
    install (Some "상수 (Acme)");
    Alcotest.(check (option string)) "the app, not the Keeper" (Some "상수 (Acme)") (app_name ());
    install None;
    Alcotest.(check (option string)) "an unread name is not made up" None (app_name ()))
;;

let pending_withdrawal () =
  with_routes (fun t routes ->
    let open Yojson.Safe.Util in
    let link = registered t in
    let owner = Some t.admin_session and query = [ "keeper", operator_keeper ] in
    let issue () =
      let answer = G.code routes (request owner) ~body:operator_body in
      Alcotest.(check int) "issued" 200 (code answer);
      let body = Yojson.Safe.from_string answer.R.body in
      let id = member "invitation_id" body |> to_string in
      let secret = member "code" body |> to_string in
      Alcotest.(check bool) "reference is separate" true (id <> secret);
      id, secret
    in
    let pending () =
      let answer = G.list routes (read owner) ~query in
      Alcotest.(check int) "list" 200 (code answer);
      Alcotest.(check bool) "private list" true
        (List.mem ("cache-control", "no-store") answer.R.headers);
      Yojson.Safe.from_string answer.R.body |> member "invitations" |> to_list
      |> List.map (fun row ->
           Alcotest.(check bool) "only management metadata" true
             (List.sort String.compare (keys row) = [ "expires_at_ms"; "invitation_id"; "issued_at_ms" ]);
           Alcotest.(check bool) "positive lifetime" true
             (to_int (member "expires_at_ms" row) > to_int (member "issued_at_ms" row));
           to_string (member "invitation_id" row))
      |> List.sort String.compare
    in
    let withdraw browser invitation_id = code (G.withdraw routes browser ~invitation_id ~query) in
    let engine_name = Result.get_ok (Authz_types.Engine_name.of_string operator_keeper) in
    let redeem text =
      Result.get_ok
        (Slack_guest_codes.redeem routes.G.codes ~now:(routes.G.login.R.now ()) ~engine_name text)
    in
    let a, first = issue () and b, second = issue () in
    let check = Alcotest.(check int) in
    check "session" 401 (withdraw (request None) a);
    check "csrf" 403 (withdraw (request ~csrf:false owner) a);
    check "other account" 403 (withdraw (request (Some t.worker_session)) a);
    check "unknown" 404 (withdraw (request owner) "unknown");
    Alcotest.(check (list string)) "both pending" (List.sort String.compare [ a; b ]) (pending ());
    check "withdraw only this invitation" 204 (withdraw (request owner) a);
    check "already withdrawn" 404 (withdraw (request owner) a);
    Alcotest.(check bool) "withdrawn code is spent" true (Option.is_none (redeem first));
    Alcotest.(check (list string)) "other invitation survives" [ b ] (pending ());
    Alcotest.(check bool) "second usable" true (Option.is_some (redeem second));
    check "already redeemed" 404 (withdraw (request owner) b);
    Alcotest.(check (list string)) "none pending" [] (pending ());
    let c, _ = issue () in
    ignore (Result.get_ok (Authz_slack_link.unlink t.zone ~person:t.admin_user_id link));
    check "suspended" 403 (withdraw (request owner) c);
    Alcotest.(check (list string)) "hidden on suspension" [] (pending ()))
;;

(* A damaged file of codes stops invitations alone. The owner still sees the
   guests and takes one off, and is not shown an empty list of invitations. *)
let unreadable_codes_leave_the_guests_in_reach () =
  with_routes (fun t routes ->
    let open Yojson.Safe.Util in
    ignore (registered t);
    let owner = Some t.admin_session and query = [ "keeper", operator_keeper ] in
    let team_id = Result.get_ok (Authz_types.Slack_team_id.of_string "T0TEAM1") in
    let slack_user_id = Result.get_ok (Authz_types.Slack_user_id.of_string "U0GUEST") in
    let grant_id = let_in t ~keeper:operator_keeper ~owner:t.admin_user_id ~team_id ~slack_user_id "invited" in
    let issue () = G.code routes (request owner) ~body:operator_body in
    let body_of (answer : R.answer) = Yojson.Safe.from_string answer.R.body in
    let invitation_id = body_of (issue ()) |> member "invitation_id" |> to_string in
    ignore
      (Result.get_ok
         (Authz_local_operator.write_private_file ~base_path:t.F.base_path
            ~filename:"slack-guest-codes.json" "{}"));
    let listed () =
      let answer = G.list routes (read owner) ~query in
      Alcotest.(check int) "the list still answers" 200 (code answer);
      body_of answer
    in
    Alcotest.check json "the invitations are not known" `Null (listed () |> member "invitations");
    Alcotest.(check (list string)) "the guest is listed" [ grant_id ]
      (listed () |> member "grants" |> to_list |> List.map (fun row -> member "grant_id" row |> to_string));
    let refused = issue () in
    Alcotest.(check int) "no code" 500 (code refused);
    Alcotest.(check string) "why" "guest_invitation_not_saved" (body_of refused |> member "code" |> to_string);
    Alcotest.(check int) "a withdrawal that did not happen is not confirmed" 500
      (code (G.withdraw routes (request owner) ~invitation_id ~query));
    Alcotest.(check int) "the guest is taken off" 204
      (code (G.revoke routes (request owner) ~grant_id ~query)))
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
    ignore (registered t);
    let taken cookie body = G.code routes (request (Some cookie)) ~body in
    let keeper_body keeper = Printf.sprintf {|{"keeper":%S}|} keeper in
    let answer = taken t.admin_session (keeper_body operator_keeper) in
    Alcotest.(check int) "taken" 200 (code answer);
    Alcotest.(check bool)
      "no cache keeps it"
      true
      (List.mem ("cache-control", "no-store") answer.R.headers);
    let guest_code =
      match Yojson.Safe.from_string answer.R.body with
      | `Assoc [ ("code", `String guest_code); ("app_name", `Null); ("invitation_id", `String _);
                 ("issued_at_ms", `Int issued); ("expires_at_ms", `Int expires) ]
        when expires > issued -> guest_code
      | _ -> Alcotest.fail "missing invitation reference, lifetime or code"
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
         (fun (id, _) -> Authz_types.User_id.to_string id)
         (Result.get_ok
            (Slack_guest_codes.redeem routes.G.codes ~now:(routes.G.login.R.now ()) ~engine_name guest_code)));
    List.iter
      (fun (label, cookie, body, status) ->
        Alcotest.(check int) label status (code (taken cookie body)))
      [ "a member on an Operator Keeper", t.worker_session, keeper_body operator_keeper, 403
      ; "an Admin on another person's Keeper", t.admin_session, keeper_body person_keeper, 403
      ; "a Keeper nobody made", t.admin_session, keeper_body "nowhere", 403
      ; "a body that names more", t.admin_session, person_body ~keeper:operator_keeper (), 400
      ])
;;

(* The server registers the list and the revocation on one path
   and the guest code on another, each behind the browser session. *)
let the_route_table () =
  with_routes (fun (_ : F.t) routes ->
    let router = Server_login_http.add_slack_guest_routes routes (Http.Router.create ()) in
    let entries = Http.Router.routes router in
    Alcotest.(check (list string))
      "the paths"
      [ G.code_path; G.code_entry_prefix; G.path; G.entry_prefix; G.profiles_path ]
      (List.sort String.compare (List.map (fun route -> route.Http.Router.path) entries));
    Alcotest.(check (list string))
      "the methods"
      [ "DELETE"; "DELETE"; "GET"; "GET"; "POST" ]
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

let () =
  Alcotest.run "slack_guest_routes"
    [ "guest invitations",
      [ Alcotest.test_case "installation changes allow only removal" `Quick installation_changes_allow_only_removal
      ; Alcotest.test_case "owner and session" `Quick only_the_registered_owner_issues_codes
      ; Alcotest.test_case "the path and the registration must both stand" `Quick patch_failures_do_not_issue_codes
      ; Alcotest.test_case "list and revoke" `Quick list_and_revoke
      ; Alcotest.test_case "another Admin sees and ends a guest" `Quick another_admin_sees_and_ends_a_guest
      ; Alcotest.test_case "a person's Keeper" `Quick the_guests_of_a_persons_keeper_stay_with_its_owner
      ; Alcotest.test_case "a half-done removal says so" `Quick a_half_done_removal_says_so
      ; Alcotest.test_case "only the number before registration" `Quick before_registration_only_the_number_is_told
      ; Alcotest.test_case "name belongs to a single invitation" `Quick names_follow_only_the_current_invitation
      ; Alcotest.test_case "the owner reads who everyone is" `Quick
          the_owner_reads_who_everyone_on_the_card_is
      ; Alcotest.test_case "the operator's list is not read through a person's Keeper" `Quick
          the_operators_list_is_not_read_through_a_persons_keeper
      ; Alcotest.test_case "Slack names the accounts of the open app" `Quick
          slack_names_the_accounts_of_the_open_app
      ; Alcotest.test_case "a code names the open app" `Quick a_code_comes_with_the_name_of_the_open_app
      ; Alcotest.test_case "list and withdraw unused codes" `Quick pending_withdrawal
      ; Alcotest.test_case "unreadable codes leave the guests in reach" `Quick
          unreadable_codes_leave_the_guests_in_reach
      ; Alcotest.test_case "code scope" `Quick a_person_who_may_change_the_keeper_takes_a_code
      ; Alcotest.test_case "no direct grant endpoint" `Quick the_route_table
      ] ]
;;
