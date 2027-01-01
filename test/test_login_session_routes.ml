(* Where people are signed in and with which tokens, as the routes answer it
   (RFC a-person-sees-and-ends-where-they-are-signed-in): a person lists and
   ends their own, an Admin lists what acts and ends anybody's. The accounts are
   those of the shared fixture, on real files in a temporary directory. The
   clock is a reference the case moves. No network. *)

module Bs = Authz_browser_session
module C = Login_credential_routes
module P = Login_pat_routes
module Q = Authz_browser_request
module R = Login_routes
module Rbac = Masc_test_rbac_fixture
module S = Login_session_routes
module T = Authz_types
module Token = Authz_credential_token
module Use = Authz_credential_use

let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let with_accounts f =
  let clock = ref Rbac.default_now_ms in
  Rbac.with_fixture_eio ~now_ms:(fun () -> !clock) (fun t -> f ~clock t)
;;

let request ?(method_ = Q.Unsafe) ?(origin = Q.Same_origin) ?(csrf = true) cookie =
  { Q.method_
  ; session_cookie =
      (match cookie with
       | None -> Q.No_cookie
       | Some cookie -> Q.One_cookie (Bs.Cookie.to_value cookie))
  ; bearer = false
  ; query_credential = false
  ; origin
  ; csrf = (if csrf then Option.map Bs.csrf_token cookie else None)
  }
;;

let changing cookie = request (Some cookie)
let reading cookie = request ~method_:Q.Safe ~csrf:false (Some cookie)
let code (answer : R.answer) = R.status_code answer.status
let body (answer : R.answer) = Yojson.Safe.from_string answer.body

(* The cookies an answer sets in the browser. *)
let cookies (answer : R.answer) =
  List.filter_map
    (fun (name, value) -> if String.equal name "set-cookie" then Some value else None)
    answer.headers
;;

let written label = function
  | Ok value -> value
  | Error error -> Alcotest.failf "%s: %s" label (Authz_write.error_to_string error)
;;

(* The server draws an id of hex digits. An [id] from ["g"] on sorts after all of
   those, for a case that must not pass by the order of the ids. *)
let sign_in ?id (t : Rbac.t) user_id =
  let draw =
    match id with
    | None -> t.login_routes.R.draw
    | Some id -> fun () -> id
  in
  written "a sign-in" (Bs.issue t.zone ~user_id ~draw ~replaces:None)
;;

let id cookie = T.Session_id.to_string (Bs.Cookie.session_id cookie)

(* Judged as the gate judges a request. *)
let judged (t : Rbac.t) authenticate =
  match Authz_zone.read t.zone with
  | Error uncertain -> Alcotest.failf "no decision: %s" (Authz_zone.uncertain_to_string uncertain)
  | Ok trusted -> Result.is_ok (authenticate trusted ~now_ms:(t.now_ms ()))
;;

let acts t cookie =
  judged t (fun trusted ~now_ms -> Bs.authenticate trusted ~now_ms cookie)
;;

let pat_acts t token =
  judged t (fun trusted ~now_ms -> Authz_pat.authenticate trusted ~now_ms token)
;;

(* The log takes the next [records] and no more, and what [ask] answers then.
   The next process of the server reads the same files. *)
let when_the_log_stops_after (t : Rbac.t) ~records ask =
  let left = ref records in
  let stop_when_none_is_left () = if !left <= 0 then Unix.chmod t.log_path 0o400 in
  stop_when_none_is_left ();
  let unsubscribe =
    Authz_zone.subscribe (fun (_ : Authz_zone.publication) ->
      decr left;
      stop_when_none_is_left ())
  in
  let answer =
    Fun.protect
      ~finally:(fun () ->
        unsubscribe ();
        Unix.chmod t.log_path 0o600)
      ask
  in
  match
    Authz_zone.open_at_start
      ~changes:None
      ~now_ms:t.now_ms
      ~log_path:t.log_path
      ~store_path:t.store_path
  with
  | Ok zone -> answer, { t with Rbac.zone; login_routes = { t.login_routes with R.zone } }
  | Error error -> Alcotest.failf "not opened again: %s" (Authz_zone.open_error_to_string error)
;;

let skip_for_superuser () = if Unix.geteuid () = 0 then Alcotest.skip ()

(* The routes for a request that is judged while [other_request] runs. They read
   the clock once the snapshot is taken, and the other request runs there. *)
let meanwhile (t : Rbac.t) other_request =
  let waiting = ref (Some other_request) in
  let now () =
    let runs = !waiting in
    waiting := None;
    Option.iter (fun run -> run ()) runs;
    t.login_routes.R.now ()
  in
  { t.login_routes with R.now }
;;

(* A record of the fixture's Admin. *)
let commit_as_admin (t : Rbac.t) kind body =
  Authz_zone.commit
    t.zone
    { Authz_zone.author = Authz_records.Author.person t.admin_user_id
    ; kind
    ; body = Result.get_ok body
    }
;;

let principal t event =
  commit_as_admin t Authz_record.Kind.Principal (Authz_principal_event.to_body event)
;;

let committed label = function
  | Ok (_ : Authz_zone.committed) -> ()
  | Error error -> Alcotest.failf "%s: %s" label (Authz_zone.error_detail error)
;;

(* ---- a person's own ---- *)

let a_person_lists_where_they_are_signed_in () =
  with_accounts (fun ~clock t ->
    let first_ms = !clock in
    clock := first_ms + 1_000;
    let second_ms = !clock in
    let laptop = sign_in ~id:"laptop" t t.worker_user_id in
    let uses = Authz_zone.uses t.zone in
    Use.start uses ~now_ms:second_ms;
    Use.note
      uses
      (Use.Session (Bs.Cookie.session_id laptop))
      { Use.at_ms = second_ms + 5; client = Some "Firefox" };
    let entry cookie ~issued_at_ms ~current ~last_used_at_ms ~client =
      `Assoc
        [ "session_id", `String (id cookie)
        ; "issued_at_ms", `Int issued_at_ms
        ; "expires_at_ms", `Int (issued_at_ms + Authz_session_state.lifetime_ms)
        ; "status", `String "open"
        ; "current", `Bool current
        ; "last_used_at_ms", last_used_at_ms
        ; "client", client
        ]
    in
    let on_the_laptop =
      entry laptop ~issued_at_ms:second_ms ~last_used_at_ms:(`Int (second_ms + 5)) ~client:(`String "Firefox")
    in
    let check label cookie expected =
      let answer = S.list t.login_routes (reading cookie) in
      Alcotest.(check int) (label ^ ": " ^ answer.R.body) 200 (code answer);
      Alcotest.check
        json
        label
        (`Assoc [ "recorded_since_ms", `Int second_ms; "sessions", `List expected ])
        (body answer)
    in
    check
      "their own, the newest first"
      t.worker_session
      [ on_the_laptop ~current:false
      ; entry
          t.worker_session
          ~issued_at_ms:first_ms
          ~current:true
          ~last_used_at_ms:`Null
          ~client:`Null
      ];
    check
      "a Player reads their own too"
      t.player_session
      [ entry
          t.player_session
          ~issued_at_ms:first_ms
          ~current:true
          ~last_used_at_ms:`Null
          ~client:`Null
      ];
    clock := first_ms + Authz_session_state.lifetime_ms;
    check "one that expired is gone" laptop [ on_the_laptop ~current:true ])
;;

let a_person_ends_one_or_all_the_others () =
  with_accounts (fun ~clock:_ t ->
    let here = t.worker_session in
    let others = List.init 3 (fun (_ : int) -> sign_in t t.worker_user_id) in
    let lost = List.hd others in
    let act () = List.map (acts t) (here :: others) in
    let end_one session_id = S.end_one t.login_routes (changing here) ~session_id in
    let ended = end_one (id lost) in
    Alcotest.(check int) "one ended" 204 (code ended);
    Alcotest.(check (list string)) "this browser keeps its cookie" [] (cookies ended);
    Alcotest.(check (list bool)) "that one and no other" [ true; false; true; true ] (act ());
    let again = end_one (id lost) in
    Alcotest.(check int) "it ended already" 409 (code again);
    Alcotest.check json "a session end" (`String "session_already_ended")
      (Yojson.Safe.Util.member "code" (body again));
    Alcotest.check json "the session that ended" (`String (id lost))
      (Yojson.Safe.Util.member "session_id" (body again));
    let end_others () = body (S.end_others t.login_routes (changing here)) in
    Alcotest.check json "the two that were left" (`Assoc [ "ended", `Int 2 ]) (end_others ());
    Alcotest.(check (list bool)) "this browser stays" [ true; false; false; false ] (act ());
    Alcotest.check json "nothing is left to end" (`Assoc [ "ended", `Int 0 ]) (end_others ());
    Alcotest.(check (pair bool bool))
      "nobody else was signed out"
      (true, true)
      (acts t t.admin_session, acts t t.player_session);
    let out = end_one (id here) in
    Alcotest.(check int) "the one of the request" 204 (code out);
    Alcotest.(check (list string))
      "takes the cookie from the browser"
      [ Q.clear_session_cookie ]
      (cookies out);
    Alcotest.(check bool) "and is signed out" false (acts t here))
;;

(* What a Member is told of an Admin's session is what they are told of an id
   that nothing has, before it ended and after. *)
let an_admin_ends_anybodys_and_a_member_their_own () =
  with_accounts (fun ~clock:_ t ->
    let admins = id (sign_in t t.admin_user_id) in
    let not_theirs label session_id =
      let answer = S.end_one t.login_routes (changing t.worker_session) ~session_id in
      Alcotest.(check int) label 404 (code answer);
      Alcotest.check
        json
        label
        (`Assoc [ "error", `String (Printf.sprintf "no session %s is yours to end" session_id) ])
        (body answer)
    in
    not_theirs "an id that nothing has" "session-never-issued";
    not_theirs "an Admin's" admins;
    let admin_ends session_id =
      let answer = S.end_one t.login_routes (changing t.admin_session) ~session_id in
      Alcotest.(check (pair int (list string)))
        ("the Admin ends " ^ session_id)
        (204, [])
        (code answer, cookies answer)
    in
    admin_ends admins;
    not_theirs "an Admin's that ended" admins;
    admin_ends (id t.worker_session);
    Alcotest.(check bool) "the Member is signed out" false (acts t t.worker_session);
    Alcotest.(check int)
      "a Player ends their own"
      204
      (code
         (S.end_one t.login_routes (changing t.player_session) ~session_id:(id t.player_session))))
;;

let one_that_ended_meanwhile_is_not_counted () =
  with_accounts (fun ~clock:_ t ->
    let first = sign_in t t.worker_user_id in
    let second = sign_in t t.worker_user_id in
    let the_first_ends () =
      written
        "the other request"
        (Bs.sign_out t.zone ~user_id:t.worker_user_id (Bs.Cookie.session_id first))
    in
    let answer = S.end_others (meanwhile t the_first_ends) (changing t.worker_session) in
    Alcotest.check json answer.R.body (`Assoc [ "ended", `Int 1 ]) (body answer);
    Alcotest.(check (list bool))
      "both ended"
      [ true; false; false ]
      (List.map (acts t) [ t.worker_session; first; second ]))
;;

(* The one whose end did not reach the log does not act, and its person sees
   that it is not over. Asking again goes on from there. *)
let a_log_that_stops_half_way () =
  skip_for_superuser ();
  with_accounts (fun ~clock:_ t ->
    let here = t.worker_session in
    let (_ : Bs.Cookie.t list) = List.init 3 (fun (_ : int) -> sign_in t t.worker_user_id) in
    let stopped, t =
      when_the_log_stops_after t ~records:1 (fun () ->
        S.end_others t.login_routes (changing here))
    in
    Alcotest.(check int) stopped.R.body 503 (code stopped);
    Alcotest.check
      json
      "how many ended before"
      (`Int 1)
      (Yojson.Safe.Util.member "ended" (body stopped));
    let statuses () =
      let open Yojson.Safe.Util in
      body (S.list t.login_routes (reading here))
      |> member "sessions"
      |> to_list
      |> List.map (fun row -> member "status" row |> to_string)
      |> List.sort String.compare
    in
    Alcotest.(check (list string))
      "what is left"
      [ "open"; "open"; "revocation_pending" ]
      (statuses ());
    Alcotest.check
      json
      "the same request ends the rest"
      (`Assoc [ "ended", `Int 2 ])
      (body (S.end_others t.login_routes (changing here)));
    Alcotest.(check (list string)) "this browser stays" [ "open" ] (statuses ()))
;;

(* ---- everybody's ---- *)

(* The rows of one list as two of their members, sorted. *)
let rows answer ~list ~key ~whose =
  let open Yojson.Safe.Util in
  body answer
  |> member list
  |> to_list
  |> List.map (fun row -> member key row |> to_string, member whose row |> to_string)
  |> List.sort compare
;;

let pairs = Alcotest.(list (pair string string))
let user = T.User_id.to_string
let pat_id token = T.Pat_id.to_string (Token.Pat.id token)

(* What ending all of a person answers. *)
let counts user_id ~sessions ~pats =
  `Assoc
    [ "user_id", `String (user user_id)
    ; "ended_sessions", `Int sessions
    ; "ended_pats", `Int pats
    ]
;;

let an_admin_reads_what_acts () =
  with_accounts (fun ~clock t ->
    let issued_at_ms = !clock in
    let read () = C.list t.login_routes (reading t.admin_session) in
    let sessions answer = rows answer ~list:"sessions" ~key:"session_id" ~whose:"user_id" in
    let pats answer = rows answer ~list:"pats" ~key:"pat_id" ~whose:"user_id" in
    let all = read () in
    Alcotest.(check int) all.R.body 200 (code all);
    Alcotest.check
      pairs
      "each session and whose it is"
      (List.sort
         compare
         [ id t.admin_session, user t.admin_user_id
         ; id t.worker_session, user t.worker_user_id
         ; id t.player_session, user t.player_user_id
         ])
      (sessions all);
    Alcotest.check
      pairs
      "each token and whose it is"
      (List.sort
         compare
         [ pat_id t.admin_pat, user t.admin_user_id; pat_id t.worker_pat, user t.worker_user_id ])
      (pats all);
    let one_day_ms = 24 * 60 * 60 * 1000 in
    let the_members ~list =
      let open Yojson.Safe.Util in
      body all
      |> member list
      |> to_list
      |> List.filter (fun row -> String.equal (user t.worker_user_id) (member "user_id" row |> to_string))
      |> fun rows -> `List rows
    in
    Alcotest.check
      json
      "all of a session"
      (`List
          [ `Assoc
              [ "session_id", `String (id t.worker_session)
              ; "issued_at_ms", `Int issued_at_ms
              ; "expires_at_ms", `Int (issued_at_ms + Authz_session_state.lifetime_ms)
              ; "status", `String "open"
              ; "current", `Bool false
              ; "last_used_at_ms", `Null
              ; "client", `Null
              ; "user_id", `String (user t.worker_user_id)
              ]
          ])
      (the_members ~list:"sessions");
    Alcotest.check
      json
      "all of a token"
      (`List
          [ `Assoc
              [ "pat_id", `String (pat_id t.worker_pat)
              ; "name", `Null
              ; ( "scope"
                , Authz_body.to_yojson
                    (Result.get_ok (Authz_scope_body.to_body T.Authorization_scope.all)) )
              ; "issued_at_ms", `Int issued_at_ms
              ; "expires_at_ms", `Int (issued_at_ms + one_day_ms)
              ; "status", `String "open"
              ; "last_used_at_ms", `Null
              ; "client", `Null
              ; "user_id", `String (user t.worker_user_id)
              ]
          ])
      (the_members ~list:"pats");
    let service =
      `Assoc
        [ ( "credential_id"
          , `String
              (T.Service_credential_id.to_string (Token.Service_credential.id t.service_credential))
          )
        ; "service_id", `String "fixture-service"
        ; "issued_at_ms", `Int issued_at_ms
        ; "status", `String "open"
        ; "last_used_at_ms", `Null
        ; "client", `Null
        ]
    in
    let guest =
      `Assoc
        [ ( "credential_id"
          , `String
              (T.Player_credential_id.to_string (Token.Player_credential.id t.player_credential)) )
        ; "player_name", `String "fixture-guest"
        ; "issued_at_ms", `Int issued_at_ms
        ; "expires_at_ms", `Int (issued_at_ms + one_day_ms)
        ; "status", `String "open"
        ; "last_used_at_ms", `Null
        ; "client", `Null
        ]
    in
    let list_of answer name = Yojson.Safe.Util.member name (body answer) in
    let person user_id ~identity ~role =
      `Assoc
        [ "user_id", `String (user user_id)
        ; "identity", `Assoc (List.map (fun (field, value) -> field, `String value) identity)
        ; "role", `String role
        ]
    in
    Alcotest.check
      json
      "who the people of the rows are, by their ids"
      (`List
          [ person t.admin_user_id ~identity:[ "provider", "local_operator" ] ~role:"admin"
          ; person
              t.player_user_id
              ~identity:[ "provider", "google"; "sub", "fixture-player-sub" ]
              ~role:"player"
          ; person
              t.worker_user_id
              ~identity:[ "provider", "google"; "sub", "fixture-worker-sub" ]
              ~role:"member"
          ])
      (list_of all "people");
    Alcotest.check json "the services" (`List [ service ]) (list_of all "service_credentials");
    Alcotest.check json "the guests" (`List [ guest ]) (list_of all "player_credentials");
    written
      "the Member signs out"
      (Bs.sign_out t.zone ~user_id:t.worker_user_id (Bs.Cookie.session_id t.worker_session));
    (* The tokens and the guest of the fixture end after a day. *)
    clock := issued_at_ms + one_day_ms;
    let later = read () in
    Alcotest.check
      pairs
      "a session that ended is gone"
      (List.sort
         compare
         [ id t.admin_session, user t.admin_user_id; id t.player_session, user t.player_user_id ])
      (sessions later);
    Alcotest.check pairs "and so are tokens that expired" [] (pats later);
    Alcotest.check json "and the guest" (`List []) (list_of later "player_credentials");
    Alcotest.check json "a service does not expire" (`List [ service ]) (list_of later "service_credentials"))
;;

(* A Slack guest whom a code of [owner], the registered owner of the Keeper, let
   in. *)
let let_in (t : Rbac.t) ~keeper ~owner ~user ~app_id =
  let team = "T0TEAM1" in
  let (_ : T.Slack_link_id.t) = Rbac.register_slack_owner t ~keeper ~owner ~team ~user ~app_id in
  let subject =
    Authz_slack_guest_event.By_code
      { owner_link = Rbac.slack_owner_link t ~keeper
      ; team_id = Result.get_ok (T.Slack_team_id.of_string team)
      ; slack_user_id = Result.get_ok (T.Slack_user_id.of_string "U0GUEST1")
      }
  in
  written
    ("a guest of " ^ keeper)
    (Authz_slack_guest.grant
       t.zone
       ~author:owner
       ~engine_name:(Result.get_ok (T.Engine_name.of_string keeper))
       ~subject
       ~draw:t.login_routes.R.draw)
;;

(* An end that did not reach the log holds back the one credential, and it stays
   in the list to be ended again. A stop that did not holds back all of the
   person, and the list has nothing of theirs. *)
let what_did_not_reach_the_log () =
  skip_for_superuser ();
  with_accounts (fun ~clock:_ t ->
    let refused label (result, t) =
      Alcotest.(check bool) (label ^ " did not reach the log") true (Result.is_error result);
      t
    in
    Rbac.register_operator_keeper t "luna";
    let guest = let_in t ~keeper:"luna" ~owner:t.admin_user_id ~user:"UADMIN" ~app_id:"A1" in
    Rbac.create_person_keeper
      t
      ~owner:t.worker_user_id
      ~keeper_id:"keeper-w"
      ~engine_name:"worker-keeper";
    let (_ : T.Slack_guest_grant_id.t) =
      let_in t ~keeper:"worker-keeper" ~owner:t.worker_user_id ~user:"UWORKER" ~app_id:"A2"
    in
    let t =
      when_the_log_stops_after t ~records:0 (fun () ->
        Authz_service_credential.revoke t.zone (Token.Service_credential.id t.service_credential))
      |> refused "the end of the Service credential"
    in
    let t =
      when_the_log_stops_after t ~records:0 (fun () ->
        Authz_pat.revoke t.zone ~user_id:t.admin_user_id (Token.Pat.id t.admin_pat))
      |> refused "the end of the Admin's token"
    in
    let t =
      when_the_log_stops_after t ~records:0 (fun () ->
        Authz_slack_guest.revoke t.zone ~author:t.admin_user_id guest)
      |> refused "the end of the Slack guest"
    in
    let t =
      when_the_log_stops_after t ~records:0 (fun () ->
        principal t (Authz_principal_event.Disabled { user_id = t.worker_user_id }))
      |> refused "the stop of the Member"
    in
    let all = C.list t.login_routes (reading t.admin_session) in
    Alcotest.check
      pairs
      "the Service credential"
      [ ( T.Service_credential_id.to_string (Token.Service_credential.id t.service_credential)
        , "revocation_pending" )
      ]
      (rows all ~list:"service_credentials" ~key:"credential_id" ~whose:"status");
    let token_is_held = [ pat_id t.admin_pat, "revocation_pending" ] in
    Alcotest.check
      pairs
      "the Admin's token, and none of the Member's"
      token_is_held
      (rows all ~list:"pats" ~key:"pat_id" ~whose:"status");
    Alcotest.check
      pairs
      "the Admin's own list says the same"
      token_is_held
      (rows
         (P.list t.login_routes (reading t.admin_session))
         ~list:"pats"
         ~key:"pat_id"
         ~whose:"status");
    Alcotest.check
      pairs
      "the Slack guest, and none of the Member's Keeper"
      [ T.Slack_guest_grant_id.to_string guest, "revocation_pending" ]
      (rows all ~list:"slack_guests" ~key:"grant_id" ~whose:"status");
    Alcotest.check
      pairs
      "no session of the Member"
      (List.sort
         compare
         [ id t.admin_session, user t.admin_user_id; id t.player_session, user t.player_user_id ])
      (rows all ~list:"sessions" ~key:"session_id" ~whose:"user_id"))
;;

(* The state still reads the end of one that a stop ended, for the logs of an
   earlier version. Nobody writes one now, so the access changes do not say that
   somebody ended what the stop did. *)
let what_a_stop_ended_is_not_ended_again () =
  with_accounts (fun ~clock:_ t ->
    let user_id = t.worker_user_id in
    committed "stopped" (principal t (Authz_principal_event.Disabled { user_id }));
    committed "back" (principal t (Authz_principal_event.Enabled { user_id }));
    let admin = changing t.admin_session in
    Alcotest.(check int)
      "the session"
      409
      (code (S.end_one t.login_routes admin ~session_id:(id t.worker_session)));
    Alcotest.(check int)
      "the token"
      409
      (code (P.revoke t.login_routes admin ~pat_id:(pat_id t.worker_pat))))
;;

(* Whoever holds the cookie of a person asks for a token while an Admin ends all
   the person has: once before the sessions end, and once with a request that was
   judged before they ended. *)
let a_session_that_ends_leaves_no_token () =
  with_accounts (fun ~clock:_ t ->
    let ask_for_a_token routes cookie =
      P.issue
        routes
        (changing cookie)
        ~body:
          {|{"name":"left","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
    in
    let end_all routes =
      C.end_all_of routes (changing t.admin_session) ~user_id:(user t.worker_user_id)
    in
    let tokens () =
      Authz_pat_state.active_of_user
        (Authz_zone.snapshot t.zone).Authz_zone.state.Authz_state.pats
        t.worker_user_id
        ~now_ms:(t.now_ms ())
      |> List.length
    in
    let ended =
      end_all
        (meanwhile t (fun () ->
           Alcotest.(check int)
             "a token is issued while the session acts"
             200
             (code (ask_for_a_token t.login_routes t.worker_session))))
    in
    Alcotest.check
      json
      "that token ends with the one before it"
      (counts t.worker_user_id ~sessions:1 ~pats:2)
      (body ended);
    Alcotest.(check int) "no token acts" 0 (tokens ());
    let again = sign_in t t.worker_user_id in
    let late =
      ask_for_a_token
        (meanwhile t (fun () ->
           Alcotest.check
             json
             "the new session ends"
             (counts t.worker_user_id ~sessions:1 ~pats:0)
             (body (end_all t.login_routes))))
        again
    in
    Alcotest.(check int) ("the request comes too late: " ^ late.R.body) 401 (code late);
    Alcotest.(check int) "and leaves no token" 0 (tokens ()))
;;

(* The first record finds that its author is an Admin no more. The person is
   there, so it is not the 404 of an id that names nobody. *)
let an_admin_who_loses_the_role_half_way () =
  with_accounts (fun ~clock:_ t ->
    committed "the Member is an Admin" (Rbac.grant_worker_admin t);
    let loses_the_role () =
      committed
        "and is one no more"
        (commit_as_admin
           t
           Authz_record.Kind.Admin_assignment
           (Authz_admin_event.to_body
              (Authz_admin_event.Revoked
                 { user_id = t.worker_user_id; cause = Authz_admin_event.Operational })))
    in
    let answer =
      C.end_all_of
        (meanwhile t loses_the_role)
        (changing t.worker_session)
        ~user_id:(user t.player_user_id)
    in
    Alcotest.(check int) answer.R.body 403 (code answer);
    Alcotest.(check bool) "the guest stays signed in" true (acts t t.player_session))
;;

let an_admin_ends_all_of_a_person () =
  with_accounts (fun ~clock:_ t ->
    let elsewhere = sign_in t t.worker_user_id in
    let end_all user_id =
      C.end_all_of t.login_routes (changing t.admin_session) ~user_id:(user user_id)
    in
    let answer = end_all t.worker_user_id in
    Alcotest.check
      json
      "every sign-in and token"
      (counts t.worker_user_id ~sessions:2 ~pats:1)
      (body answer);
    Alcotest.(check (list string)) "the Admin stays signed in" [] (cookies answer);
    Alcotest.(check (list bool))
      "none of them acts"
      [ false; false; false ]
      [ acts t t.worker_session; acts t elsewhere; pat_acts t t.worker_pat ];
    Alcotest.(check bool)
      "the person is a member still and signs in"
      true
      (acts t (sign_in t t.worker_user_id));
    let own = end_all t.admin_user_id in
    Alcotest.check json "an Admin's own" (counts t.admin_user_id ~sessions:1 ~pats:1) (body own);
    Alcotest.(check (list string))
      "take the cookie from the browser"
      [ Q.clear_session_cookie ]
      (cookies own))
;;

(* An Admin who ends their own needs the session of the request to ask again,
   so it goes after the others. *)
let the_session_of_the_request_goes_last () =
  skip_for_superuser ();
  with_accounts (fun ~clock:_ t ->
    let elsewhere = List.map (fun id -> sign_in ~id t t.admin_user_id) [ "laptop"; "phone" ] in
    let end_my_own (t : Rbac.t) =
      C.end_all_of t.login_routes (changing t.admin_session) ~user_id:(user t.admin_user_id)
    in
    let stopped, t = when_the_log_stops_after t ~records:1 (fun () -> end_my_own t) in
    Alcotest.(check int) stopped.R.body 503 (code stopped);
    let count name = Yojson.Safe.Util.member name (body stopped) in
    Alcotest.(check (pair json json))
      "one session ended, and no token"
      (`Int 1, `Int 0)
      (count "ended_sessions", count "ended_pats");
    Alcotest.(check (list string)) "the browser keeps its cookie" [] (cookies stopped);
    Alcotest.(check (list bool))
      "the session of the request acts, and neither of the others does"
      [ true; false; false ]
      (List.map (acts t) (t.admin_session :: elsewhere));
    let again = end_my_own t in
    Alcotest.check
      json
      "the same request ends the rest"
      (counts t.admin_user_id ~sessions:2 ~pats:1)
      (body again);
    Alcotest.(check (list string))
      "and takes the cookie"
      [ Q.clear_session_cookie ]
      (cookies again))
;;

let a_request_that_is_refused () =
  with_accounts (fun ~clock:_ t ->
    let r = t.login_routes in
    let worker = user t.worker_user_id in
    let ends_one request = S.end_one r request ~session_id:(id t.worker_session) in
    let ends_all request = C.end_all_of r request ~user_id:worker in
    let check label expected answer = Alcotest.(check int) label expected (code answer) in
    (* A token works for its person and does not manage what they are signed in
       with. *)
    let token_alone = { (request None) with Q.bearer = true } in
    List.iter
      (fun (label, route) ->
        check (label ^ " with no session") 401 (route (request None));
        check (label ^ " with a token alone") 401 (route token_alone))
      [ "a list", S.list r
      ; "an end", ends_one
      ; "an end of the others", S.end_others r
      ; "everybody's list", C.list r
      ; "an end of all", ends_all
      ];
    List.iter
      (fun (label, route) ->
        let admin = Some t.admin_session in
        let denied label req expected =
          let answer = route req in
          check label 403 answer;
          Alcotest.(check (option string)) label expected
            Yojson.Safe.Util.(body answer |> member "code" |> to_string_option);
          Alcotest.(check (list string)) "session is kept" [] (cookies answer)
        in
        denied (label ^ " with no CSRF token") (request ~csrf:false admin) (Some "csrf_missing");
        denied (label ^ " with a different token")
          { (request admin) with csrf = Some "other" } (Some "csrf_invalid");
        denied (label ^ " from another origin") (request ~origin:Q.Other_origin admin) None)
      [ "an end", ends_one; "an end of the others", S.end_others r; "an end of all", ends_all ];
    List.iter
      (fun (label, cookie) ->
        check (label ^ " reads everybody's") 403 (C.list r (reading cookie));
        check (label ^ " ends all of a person") 403 (ends_all (changing cookie)))
      [ "a Member", t.worker_session; "a Player", t.player_session ];
    let admin = changing t.admin_session in
    check "a session id that is none" 400 (S.end_one r admin ~session_id:"..");
    check "a person id that is none" 400 (C.end_all_of r admin ~user_id:"..");
    check "a person who is not there" 404 (C.end_all_of r admin ~user_id:"user-nobody");
    Alcotest.(check (list bool))
      "nothing ended"
      [ true; true; true ]
      (List.map (acts t) [ t.admin_session; t.worker_session; t.player_session ]))
;;

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run
    "login_session_routes"
    [ ( "one's own"
      , [ case "lists where they are signed in" a_person_lists_where_they_are_signed_in
        ; case "ends one or all the others" a_person_ends_one_or_all_the_others
        ; case "an Admin ends anybody's, a Member their own" an_admin_ends_anybodys_and_a_member_their_own
        ; case "one that ended meanwhile is not counted" one_that_ended_meanwhile_is_not_counted
        ; case "a log that stops half way" a_log_that_stops_half_way
        ] )
    ; ( "everybody's"
      , [ case "an Admin reads what acts" an_admin_reads_what_acts
        ; case "what did not reach the log" what_did_not_reach_the_log
        ; case "what a stop ended is not ended again" what_a_stop_ended_is_not_ended_again
        ; case "an Admin ends all of a person" an_admin_ends_all_of_a_person
        ; case "a session that ends leaves no token" a_session_that_ends_leaves_no_token
        ; case "an Admin who loses the role half way" an_admin_who_loses_the_role_half_way
        ; case "the session of the request goes last" the_session_of_the_request_goes_last
        ; case "refused" a_request_that_is_refused
        ] )
    ]
;;
