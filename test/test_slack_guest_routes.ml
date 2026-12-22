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
      f t (Server_login_http.slack_guest_routes t.F.login_routes ~installation:(fun _ -> app "A1" "T0TEAM1"))))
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
      [ G.code_path; G.path; G.entry_prefix ]
      (List.sort String.compare (List.map (fun route -> route.Http.Router.path) entries));
    Alcotest.(check (list string))
      "the methods"
      [ "DELETE"; "GET"; "POST" ]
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
      [ Alcotest.test_case "owner and session" `Quick only_the_registered_owner_issues_codes
      ; Alcotest.test_case "list and revoke" `Quick list_and_revoke
      ; Alcotest.test_case "code scope" `Quick a_person_who_may_change_the_keeper_takes_a_code
      ; Alcotest.test_case "no direct grant endpoint" `Quick the_route_table
      ] ]
;;
