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

let with_routes f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    F.create_person_keeper t ~owner:t.F.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
    f t (Server_login_http.slack_guest_routes t.F.login_routes))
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

let revoke_body ~keeper grant_id = Printf.sprintf {|{"keeper":%S,"grant_id":%S}|} keeper grant_id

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
  | `Assoc [ ("grants", `List grants) ] -> List.map Yojson.Safe.to_string grants
  | _ -> Alcotest.failf "no list in %S" answer.R.body
;;

let person_entry grant_id user =
  Printf.sprintf {|{"grant_id":"%s","kind":"person","team_id":"T0TEAM1","slack_user_id":"%s"}|} grant_id user
;;

let channel_entry grant_id channel =
  Printf.sprintf {|{"grant_id":"%s","kind":"channel","team_id":"T0TEAM1","channel_id":"%s"}|} grant_id channel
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
    let revoked =
      G.revoke routes (request (Some t.worker_session)) ~body:(revoke_body ~keeper:person_keeper person)
    in
    Alcotest.(check int) ("revoked: " ^ revoked.R.body) 204 (code revoked);
    Alcotest.(check (list string))
      "the channel stays"
      [ channel_entry channel "C0GENERAL" ]
      (listed routes t.worker_session person_keeper);
    Alcotest.(check int)
      "revoked again"
      404
      (code (G.revoke routes (request (Some t.worker_session)) ~body:(revoke_body ~keeper:person_keeper person)));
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
      (code (G.revoke routes (request (Some t.admin_session)) ~body:(revoke_body ~keeper:operator_keeper channel))))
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
            ~body:(revoke_body ~keeper:operator_keeper operator_grant) )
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
      (fun (name, body) ->
        let answer = G.revoke routes (request (Some t.worker_session)) ~body in
        Alcotest.(check int) (name ^ ": " ^ answer.R.body) 404 (code answer))
      [ "a grant of the Operator Keeper", revoke_body ~keeper:person_keeper operator_grant
      ; "a grant never made", revoke_body ~keeper:person_keeper "guest-never"
      ];
    Alcotest.(check int)
      "an Admin names their Keeper and the member's grant"
      404
      (code
         (G.revoke
            routes
            (request (Some t.admin_session))
            ~body:(revoke_body ~keeper:operator_keeper worker_grant)));
    Alcotest.(check int)
      "both grants stay"
      2
      (List.length (listed routes t.admin_session operator_keeper)))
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
      (G.revoke routes (request None) ~body:(revoke_body ~keeper:person_keeper "guest-1"));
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
      (fun body -> status body 400 (G.revoke routes (request (Some t.worker_session)) ~body))
      [ "not json"
      ; {|{"grant_id":"guest-1"}|}
      ; {|{"grant_id":"guest-1","keeper":"worker-keeper"}|}
      ; {|{"keeper":"worker-keeper","grant_id":""}|}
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

(* The server registers the three methods on one path, each behind the
   browser session. *)
let the_route_table () =
  with_routes (fun (_ : F.t) routes ->
    let router = Server_login_http.add_slack_guest_routes routes (Http.Router.create ()) in
    let entries = Http.Router.routes router in
    Alcotest.(check (list string))
      "the paths"
      [ G.path; G.path; G.path ]
      (List.map (fun route -> route.Http.Router.path) entries);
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
  Alcotest.run
    "slack_guest_routes"
    [ ( "grants"
      , [ Alcotest.test_case "the owner grants, lists and revokes" `Quick the_owner_grants_lists_and_revokes
        ; Alcotest.test_case "an Admin on an Operator Keeper" `Quick an_admin_grants_on_an_operator_keeper
        ; Alcotest.test_case "a guest granted twice" `Quick a_guest_granted_twice_is_a_conflict
        ] )
    ; ( "refused"
      , [ Alcotest.test_case
            "a Keeper the person may not change"
            `Quick
            a_keeper_the_person_may_not_change_is_refused
        ; Alcotest.test_case "a grant of another Keeper" `Quick a_grant_of_another_keeper_is_not_found
        ; Alcotest.test_case "refused requests write nothing" `Quick refused_requests_write_nothing
        ] )
    ; "server", [ Alcotest.test_case "the route table" `Quick the_route_table ]
    ]
;;
