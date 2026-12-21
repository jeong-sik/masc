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

let with_routes f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    Masc_test_deps.with_workspace t.F.base_path (fun () ->
      F.create_person_keeper t ~owner:t.F.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
      let routes =
        Server_login_http.slack_guest_routes t.F.login_routes
          ~installation:(fun _ -> app "A1" "T0TEAM1") in
      f t { routes with G.codes = Slack_guest_codes.create () }))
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
      let routes = { routes with G.installation = (fun _ -> next) } in
      let listed = G.list routes (read cookie) ~query |> json in
      Alcotest.(check string) "state" state (listed |> member "owner" |> member "state" |> to_string);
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
    ignore (grant (Person { team_id; slack_user_id }) "direct");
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
    Alcotest.(check (list string)) "only the invitation" [ "invited" ] (grants ());
    Alcotest.(check int) "other user" 403 (revoke t.worker_session);
    Alcotest.(check int) "owner" 204 (revoke t.admin_session);
    Alcotest.(check (list string)) "revoked" [] (grants ());
    Alcotest.(check int) "already revoked" 404 (revoke t.admin_session))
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
    let redeem text = Slack_guest_codes.redeem routes.G.codes ~now:(routes.G.login.R.now ()) ~engine_name text in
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
      | `Assoc [ ("code", `String guest_code); ("invitation_id", `String _);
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

(* The server registers the list and the revocation on one path
   and the guest code on another, each behind the browser session. *)
let the_route_table () =
  with_routes (fun (_ : F.t) routes ->
    let router = Server_login_http.add_slack_guest_routes routes (Http.Router.create ()) in
    let entries = Http.Router.routes router in
    Alcotest.(check (list string))
      "the paths"
      [ G.code_path; G.code_entry_prefix; G.path; G.entry_prefix ]
      (List.sort String.compare (List.map (fun route -> route.Http.Router.path) entries));
    Alcotest.(check (list string))
      "the methods"
      [ "DELETE"; "DELETE"; "GET"; "POST" ]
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
      ; Alcotest.test_case "list and revoke" `Quick list_and_revoke
      ; Alcotest.test_case "list and withdraw unused codes" `Quick pending_withdrawal
      ; Alcotest.test_case "code scope" `Quick a_person_who_may_change_the_keeper_takes_a_code
      ; Alcotest.test_case "no direct grant endpoint" `Quick the_route_table
      ] ]
;;
