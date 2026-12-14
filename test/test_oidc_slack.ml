(* Sign in with Slack, with Slack played by the test: the ID token is signed
   with an RSA key made for the run, the token endpoint and the JWKS are
   functions of the test. The claim checks, the authorization URL, the
   answer of the token endpoint, and the transaction of a Slack link. No
   network. *)

module T = Oidc_login_transaction
module X = Oidc_slack_exchange

let client_id = "fixture-client.slack"
let redirect_uri = "https://masc.example/auth/slack/link/callback"
let nonce = "nonce-of-this-link"
let team = "T0FIXTURE1"
let user = "U0FIXTURE1"

(* 2026-12-14T00:00:00Z. *)
let now_s = 1_797_206_400

let instant_of_s seconds =
  match Ptime.of_float_s (Float.of_int seconds) with
  | Some instant -> instant
  | None -> Alcotest.fail "the clock left the range of Ptime"
;;

let now = instant_of_s now_s
let now_ms = now_s * 1000

let client =
  match Login_client.make ~client_id ~client_secret:"fixture-secret" ~redirect_uri with
  | Ok client -> client
  | Error error -> Alcotest.fail (Login_client.error_to_string error)
;;

(* One key for the run: 2048-bit generation is slow. *)
let key =
  lazy
    (Mirage_crypto_rng_unix.use_default ();
     Jose.Jwk.make_priv_rsa ~use:`Sig (Mirage_crypto_pk.Rsa.generate ~bits:2048 ()))
;;

let jwks () =
  Yojson.Safe.to_string
    (`Assoc [ "keys", `List [ Jose.Jwk.to_pub_json (Jose.Jwk.pub_of_priv (Lazy.force key)) ] ])
;;

let sign claims =
  let key = Lazy.force key in
  match
    Jose.Jws.sign
      ~header:(Jose.Header.make_header ~typ:"JWT" key)
      ~payload:(Yojson.Safe.to_string (`Assoc claims))
      key
  with
  | Ok jws -> Jose.Jws.to_string jws
  | Error (`Msg message) -> Alcotest.fail message
;;

let claims
  ?(iss = `String Oidc_slack.issuer)
  ?(aud = `String client_id)
  ?(exp = now_s + 3600)
  ?(nonce = nonce)
  ?(team = Some (`String team))
  ?(user = Some (`String user))
  ?(sub = "sub-not-the-user-id")
  ()
  =
  [ "iss", iss; "aud", aud; "sub", `String sub; "nonce", `String nonce; "iat", `Int now_s; "exp", `Int exp ]
  @ (match team with
     | Some team -> [ "https://slack.com/team_id", team ]
     | None -> [])
  @
  match user with
  | Some user -> [ "https://slack.com/user_id", user ]
  | None -> []
;;

let identity_label = function
  | Ok identity ->
    Printf.sprintf
      "%s/%s"
      (Authz_types.Slack_team_id.to_string (Oidc_slack.team_id identity))
      (Authz_types.Slack_user_id.to_string (Oidc_slack.slack_user_id identity))
  | Error (Oidc_slack.Signature_refused Oidc_id_token_signature.Expired) -> "expired"
  | Error (Oidc_slack.Signature_refused error) ->
    "signature: " ^ Oidc_id_token_signature.error_to_string error
  | Error Oidc_slack.Payload_not_an_object -> "not an object"
  | Error Oidc_slack.Issuer_not_slack -> "not slack"
  | Error Oidc_slack.Audience_is_a_list -> "audience list"
  | Error Oidc_slack.Audience_not_this_client -> "another client"
  | Error Oidc_slack.Nonce_differs -> "nonce differs"
  | Error Oidc_slack.Team_id_missing -> "no team"
  | Error (Oidc_slack.Team_id_invalid (_ : Authz_id.error)) -> "team invalid"
  | Error Oidc_slack.User_id_missing -> "no user"
  | Error (Oidc_slack.User_id_invalid (_ : Authz_id.error)) -> "user invalid"
;;

let verified claims =
  identity_label (Oidc_slack.verify ~jwks:(jwks ()) ~now ~client_id ~nonce (sign claims))
;;

(* ---- the claims ---- *)

let the_slack_account_comes_from_the_slack_claims () =
  Alcotest.(check string) "a token of this link" (team ^ "/" ^ user) (verified (claims ()))
;;

let a_token_of_another_link_is_refused () =
  let cases =
    [ "issuer", claims ~iss:(`String "https://accounts.google.com") (), "not slack"
    ; "no issuer", claims ~iss:`Null (), "not slack"
    ; "audience", claims ~aud:(`String "another-client") (), "another client"
    ; "audience list", claims ~aud:(`List [ `String client_id ]) (), "audience list"
    ; "expired", claims ~exp:(now_s - 1) (), "expired"
    ; "nonce", claims ~nonce:"another-nonce" (), "nonce differs"
    ; "no team", claims ~team:None (), "no team"
    ; "team not a string", claims ~team:(Some (`Int 7)) (), "no team"
    ; "team lowercase", claims ~team:(Some (`String "t0fixture1")) (), "team invalid"
    ; "no user", claims ~user:None (), "no user"
    ; "user with a dash", claims ~user:(Some (`String "U-1")) (), "user invalid"
    ]
  in
  List.iter (fun (label, claims, expected) -> Alcotest.(check string) label expected (verified claims)) cases
;;

let a_token_of_another_key_set_is_refused () =
  let other_jwks = {|{"keys":[]}|} in
  Alcotest.(check string)
    "no key"
    "signature: unknown_key_id"
    (identity_label
       (Oidc_slack.verify ~jwks:other_jwks ~now ~client_id ~nonce (sign (claims ()))))
;;

(* ---- the authorization request ---- *)

let query_of url =
  let uri = Uri.of_string url in
  ( Printf.sprintf
      "%s://%s%s"
      (Option.value ~default:"" (Uri.scheme uri))
      (Option.value ~default:"" (Uri.host uri))
      (Uri.path uri)
  , Uri.query uri )
;;

let one query name =
  match List.assoc_opt name query with
  | Some [ value ] -> Some value
  | Some _ | None -> None
;;

let the_authorization_url_names_this_link () =
  let team_id =
    match Authz_types.Slack_team_id.of_string team with
    | Ok team_id -> team_id
    | Error (_ : Authz_id.error) -> Alcotest.fail "fixture team refused"
  in
  let address, query =
    query_of (X.authorization_url client ~state:"state-1" ~nonce:"nonce-1" ~team:(Some team_id))
  in
  Alcotest.(check string) "endpoint" Oidc_slack.authorization_endpoint address;
  List.iter
    (fun (name, expected) ->
      Alcotest.(check (option string)) name (Some expected) (one query name))
    [ "response_type", "code"
    ; "scope", "openid profile"
    ; "client_id", client_id
    ; "redirect_uri", redirect_uri
    ; "state", "state-1"
    ; "nonce", "nonce-1"
    ; "team", team
    ];
  Alcotest.(check (list string))
    "no PKCE and nothing else"
    [ "client_id"; "nonce"; "redirect_uri"; "response_type"; "scope"; "state"; "team" ]
    (List.sort String.compare (List.map fst query));
  let _, without_team = query_of (X.authorization_url client ~state:"s" ~nonce:"n" ~team:None) in
  Alcotest.(check (option string)) "no team hint" None (one without_team "team")
;;

(* ---- the token answer ---- *)

let answer_label answer =
  match X.id_token_of_answer answer with
  | Ok token -> "token " ^ token
  | Error (X.Token_refused { status; error }) ->
    Printf.sprintf "refused %d %s" status (Option.value ~default:"-" error)
  | Error X.Token_answer_malformed -> "malformed"
  | Error (X.Token_unavailable (_ : string) | X.Keys_unavailable (_ : string) | X.Identity_refused _) ->
    "other"
;;

let the_token_answer_is_read_as_slack_writes_it () =
  let answer ?(status = 200) body = { Login_transport.status; headers = []; body } in
  List.iter
    (fun (label, response, expected) -> Alcotest.(check string) label expected (answer_label response))
    [ ( "ok"
      , answer {|{"ok":true,"access_token":"fixture-access","token_type":"Bearer","id_token":"a.b.c"}|}
      , "token a.b.c" )
    ; "ok false", answer {|{"ok":false,"error":"invalid_code"}|}, "refused 200 invalid_code"
    ; "ok false and no error", answer {|{"ok":false}|}, "refused 200 -"
    ; "no id_token", answer {|{"ok":true,"access_token":"fixture-access"}|}, "malformed"
    ; "id_token not a string", answer {|{"ok":true,"id_token":7}|}, "malformed"
    ; "no ok", answer {|{"id_token":"a.b.c"}|}, "malformed"
    ; "ok not a bool", answer {|{"ok":"true","id_token":"a.b.c"}|}, "malformed"
    ; "not JSON", answer "<html>", "malformed"
    ; "HTTP 500", answer ~status:500 "", "refused 500 -"
    ; "HTTP 400", answer ~status:400 {|{"error":"invalid_grant"}|}, "refused 400 invalid_grant"
    ]
;;

(* ---- the exchange ---- *)

let exchange ?(token_claims = claims ()) () =
  let jwks_reads = ref 0 in
  let posted = ref [] in
  let get ~url ~headers:_ =
    if String.equal url Oidc_slack.jwks_uri
    then (
      incr jwks_reads;
      Ok { Login_transport.status = 200; headers = [ "cache-control", "max-age=600" ]; body = jwks () })
    else Alcotest.failf "a GET of %s" url
  in
  let post ~url ~headers:_ ~body =
    if not (String.equal url Oidc_slack.token_endpoint) then Alcotest.failf "a POST to %s" url;
    posted := Uri.query (Uri.of_string ("?" ^ body));
    Ok
      { Login_transport.status = 200
      ; headers = []
      ; body =
          Yojson.Safe.to_string
            (`Assoc
                [ "ok", `Bool true
                ; "access_token", `String "fixture-access"
                ; "id_token", `String (sign token_claims)
                ])
      }
  in
  jwks_reads, posted, fun cache -> X.identity ~get ~post cache ~now ~now_ms client ~code:"code-1" ~nonce
;;

let exchange_label = function
  | Ok identity -> identity_label (Ok identity)
  | Error (X.Identity_refused error) -> identity_label (Error error)
  | Error error -> X.error_to_string error
;;

let a_code_becomes_the_slack_account () =
  let jwks_reads, posted, run = exchange () in
  let cache = X.cache () in
  Alcotest.(check string) "the account" (team ^ "/" ^ user) (exchange_label (run cache));
  List.iter
    (fun (name, expected) ->
      Alcotest.(check (option string)) name (Some expected) (one !posted name))
    [ "grant_type", "authorization_code"
    ; "code", "code-1"
    ; "client_id", client_id
    ; "client_secret", "fixture-secret"
    ; "redirect_uri", redirect_uri
    ];
  Alcotest.(check string) "again" (team ^ "/" ^ user) (exchange_label (run cache));
  Alcotest.(check int) "the JWKS is kept for its max-age" 1 !jwks_reads
;;

let a_code_of_another_nonce_is_refused () =
  let _, _, run = exchange ~token_claims:(claims ~nonce:"another-nonce" ()) () in
  Alcotest.(check string) "nonce" "nonce differs" (exchange_label (run (X.cache ())))
;;

(* ---- the transaction of a link ---- *)

let person =
  match Authz_types.User_id.of_string "person-a" with
  | Ok user_id -> user_id
  | Error (_ : Authz_id.error) -> Alcotest.fail "fixture user refused"
;;

let session =
  match Authz_types.Session_id.of_string "session-a" with
  | Ok session_id -> session_id
  | Error (_ : Authz_id.error) -> Alcotest.fail "fixture session refused"
;;

let return_to =
  match T.Local_path.of_string "/auth/slack/link?team=T0FIXTURE1" with
  | Some path -> path
  | None -> Alcotest.fail "fixture path refused"
;;

let open_label = function
  | Ok (_ : T.Slack_link.taken) -> "ok"
  | Error T.Unknown -> "unknown"
  | Error T.Other_flow -> "other flow"
  | Error T.Expired -> "expired"
  | Error T.State_differs -> "state differs"
;;

let started key ~now_ms =
  match T.Slack_link.start key ~now_ms ~person ~session ~return_to with
  | Ok started -> started
  | Error T.Too_long -> Alcotest.fail "the sealed link is too long"
;;

let a_link_opens_for_the_person_and_session_that_started_it () =
  let key = T.create () in
  let started = started key ~now_ms:0 in
  match T.Slack_link.open_ key ~now_ms:1 started.sealed ~state:started.state with
  | Error error -> Alcotest.fail (T.open_error_to_string error)
  | Ok taken ->
    Alcotest.(check string) "nonce" started.nonce taken.nonce;
    Alcotest.(check string) "person" "person-a" (Authz_types.User_id.to_string taken.person);
    Alcotest.(check string) "session" "session-a" (Authz_types.Session_id.to_string taken.session);
    Alcotest.(check string)
      "return path"
      (T.Local_path.to_string return_to)
      (T.Local_path.to_string taken.return_to)
;;

let a_link_and_a_login_do_not_open_each_other () =
  let key = T.create () in
  let link = started key ~now_ms:0 in
  let google =
    match T.start key ~now_ms:0 T.Google ~invite:None ~return_to:T.Local_path.root ~replaces:None with
    | Ok started -> started
    | Error T.Too_long -> Alcotest.fail "the sealed login is too long"
  in
  Alcotest.(check string)
    "a login callback with a link"
    "other flow"
    (match T.open_ key ~now_ms:1 T.Google link.sealed ~state:link.state with
     | Ok (_ : T.google T.taken) -> "ok"
     | Error error -> open_label (Error error));
  Alcotest.(check string)
    "a link callback with a login"
    "other flow"
    (open_label (T.Slack_link.open_ key ~now_ms:1 google.sealed ~state:google.state))
;;

let a_link_is_refused_late_with_another_state_or_key () =
  let key = T.create () in
  let link = started key ~now_ms:0 in
  Alcotest.(check string)
    "late"
    "expired"
    (open_label (T.Slack_link.open_ key ~now_ms:T.lifetime_ms link.sealed ~state:link.state));
  Alcotest.(check string)
    "another state"
    "state differs"
    (open_label (T.Slack_link.open_ key ~now_ms:1 link.sealed ~state:"another-state"));
  Alcotest.(check string)
    "another key"
    "unknown"
    (open_label (T.Slack_link.open_ (T.create ()) ~now_ms:1 link.sealed ~state:link.state))
;;

let () =
  Alcotest.run
    "oidc_slack"
    [ ( "claims"
      , [ Alcotest.test_case "the Slack account comes from the Slack claims" `Quick the_slack_account_comes_from_the_slack_claims
        ; Alcotest.test_case "a token of another link is refused" `Quick a_token_of_another_link_is_refused
        ; Alcotest.test_case "a token of another key set is refused" `Quick a_token_of_another_key_set_is_refused
        ] )
    ; ( "exchange"
      , [ Alcotest.test_case "the authorization URL names this link" `Quick the_authorization_url_names_this_link
        ; Alcotest.test_case "the token answer is read as Slack writes it" `Quick the_token_answer_is_read_as_slack_writes_it
        ; Alcotest.test_case "a code becomes the Slack account" `Quick a_code_becomes_the_slack_account
        ; Alcotest.test_case "a code of another nonce is refused" `Quick a_code_of_another_nonce_is_refused
        ] )
    ; ( "transaction"
      , [ Alcotest.test_case "a link opens for the person and session that started it" `Quick a_link_opens_for_the_person_and_session_that_started_it
        ; Alcotest.test_case "a link and a login do not open each other" `Quick a_link_and_a_login_do_not_open_each_other
        ; Alcotest.test_case "a link is refused late, with another state, or another key" `Quick a_link_is_refused_late_with_another_state_or_key
        ] )
    ]
;;
