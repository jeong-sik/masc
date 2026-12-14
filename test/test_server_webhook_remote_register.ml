open Alcotest

module Reg = Server_webhook_remote_register

let test_build_public_webhook_url () =
  (match
     Reg.build_public_webhook_url
       ~public_origin:"https://abc-42.trycloudflare.com/"
       ~installation_id:"webhook"
       ~binding_id:"gh-events"
   with
   | Ok url ->
     check
       string
       "canonical webhook url"
       "https://abc-42.trycloudflare.com/api/v1/lane-webhooks/webhook/gh-events"
       url
   | Error msg -> fail msg);
  (match
     Reg.build_public_webhook_url
       ~public_origin:"https://hooks.example.com:8443"
       ~installation_id:"ops-hook"
       ~binding_id:"linear_1"
   with
   | Ok url ->
     check
       string
       "preserves explicit non-443 port"
       "https://hooks.example.com:8443/api/v1/lane-webhooks/ops-hook/linear_1"
       url
   | Error msg -> fail msg);
  let rejected =
    [ "http://abc.trycloudflare.com", "webhook", "gh"
    ; "https://localhost:8443", "webhook", "gh"
    ; "https://foo.localhost", "webhook", "gh"
    ; "https://127.0.0.1:8443", "webhook", "gh"
    ; "https://127.1", "webhook", "gh"
    ; "https://169.254.169.254", "webhook", "gh"
    ; "https://0.0.0.0", "webhook", "gh"
    ; "https://intranet", "webhook", "gh"
    ; "https://abc.trycloudflare.com:0", "webhook", "gh"
    ; "https://abc.trycloudflare.com/extra", "webhook", "gh"
    ; "https://abc.trycloudflare.com", "../etc", "gh"
    ; "https://abc.trycloudflare.com", "webhook", "a/b"
    ]
  in
  List.iter
    (fun (origin, inst, binding) ->
       match
         Reg.build_public_webhook_url
           ~public_origin:origin
           ~installation_id:inst
           ~binding_id:binding
       with
       | Error _ -> ()
       | Ok url -> failf "expected (%S,%S,%S) to fail, got %S" origin inst binding url)
    rejected
;;

let test_validation_rules () =
  (match Reg.validate_github_repo_slug "jeong-sik/masc.core_1" with
   | Ok (owner, repo) ->
     check string "owner" "jeong-sik" owner;
     check string "repo" "masc.core_1" repo
   | Error msg -> fail msg);
  List.iter
    (fun bad ->
       match Reg.validate_github_repo_slug bad with
       | Error _ -> ()
       | Ok _ -> failf "expected invalid repo slug %S to be rejected" bad)
    [ ""
    ; "onlyowner"
    ; "a/b/c"
    ; "-bad/repo"
    ; "bad-/repo"
    ; "owner/.."
    ; "owner/repo?foo=1"
    ; "owner/repo#frag"
    ];
  (match Reg.validate_github_events [] with
   | Ok events -> check (list string) "default github events" Reg.github_default_events events
   | Error msg -> fail msg);
  (match Reg.validate_github_events [ "push"; "pull_request"; "push" ] with
   | Ok events -> check (list string) "dedup github events" [ "push"; "pull_request" ] events
   | Error msg -> fail msg);
  (match Reg.validate_github_events [ "push"; "not_a_real_event" ] with
   | Error _ -> ()
   | Ok _ -> fail "expected unknown github event to fail");
  (match Reg.validate_linear_resource_types [] with
   | Ok types ->
     check (list string) "default linear resource types" Reg.linear_default_resource_types types
   | Error msg -> fail msg);
  match Reg.validate_linear_resource_types [ "Issue"; "UnknownType" ] with
  | Error _ -> ()
  | Ok _ -> fail "expected unknown linear resource type to fail"
;;

let test_register_github_direct_success_and_errors () =
  let captured_url = ref "" in
  let captured_headers = ref [] in
  let captured_body = ref "" in
  let secret = "super_secret_signing_key_99999" in
  let token = "ghp_super_secret_token_88888" in
  let stub_ok ~url ~headers ~body =
    captured_url := url;
    captured_headers := headers;
    captured_body := body;
    Ok (201, {|{"id": 98765, "active": true, "events": ["push", "pull_request"]}|})
  in
  (match
     Reg.register_github_direct
       ~http_post:stub_ok
       ~token
       ~repo_slug:"jeong-sik/masc"
       ~endpoint_url:"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/gh"
       ~secret
       ~events:[ "push"; "pull_request" ]
       ()
   with
   | Error err -> fail (Reg.register_error_to_string err)
   | Ok receipt ->
     check string "posted url" "https://api.github.com/repos/jeong-sik/masc/hooks" !captured_url;
     check
       (option string)
       "bearer auth header"
       (Some ("Bearer " ^ token))
       (List.assoc_opt "Authorization" !captured_headers);
     let sent = Yojson.Safe.from_string !captured_body in
     let cfg_url =
       match sent with
       | `Assoc f ->
         (match List.assoc_opt "config" f with
          | Some (`Assoc c) -> List.assoc_opt "url" c
          | Some _ | None -> None)
       | _ -> None
     in
     check
       bool
       "config.url matches"
       true
       (cfg_url = Some (`String "https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/gh"));
     check string "remote_id" "98765" receipt.remote_id;
     check string "target_label" "jeong-sik/masc" receipt.target_label;
     check
       (option string)
       "manage_url"
       (Some "https://github.com/jeong-sik/masc/settings/hooks/98765")
       receipt.manage_url);
  let stub_dup ~url:_ ~headers:_ ~body:_ =
    Ok
      ( 422
      , {|{"message":"Validation Failed","errors":[{"resource":"Hook","code":"custom","message":"Hook already exists on this repository"}]}|}
      )
  in
  (match
     Reg.register_github_direct
       ~http_post:stub_dup
       ~token
       ~repo_slug:"jeong-sik/masc"
       ~endpoint_url:"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/gh"
       ~secret
       ~events:[ "push" ]
       ()
   with
   | Error (Reg.Duplicate_webhook _) -> ()
   | Error err -> failf "expected Duplicate_webhook, got %s" (Reg.register_error_to_string err)
   | Ok _ -> fail "expected duplicate 422 error");
  let stub_short_dup ~url:_ ~headers:_ ~body:_ =
    Ok (422, {|{"message":"duplicate"}|})
  in
  (match
     Reg.register_github_direct
       ~http_post:stub_short_dup
       ~token
       ~repo_slug:"jeong-sik/masc"
       ~endpoint_url:"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/gh"
       ~secret
       ~events:[ "push" ]
       ()
   with
   | Error (Reg.Duplicate_webhook _) -> ()
   | Error err -> failf "expected Duplicate_webhook for short message, got %s" (Reg.register_error_to_string err)
   | Ok _ -> fail "expected short duplicate 422 error");
  let stub_transport_leak ~url:_ ~headers:_ ~body:_ =
    Error (Printf.sprintf "connection reset sending %s" token)
  in
  (match
     Reg.register_github_direct
       ~http_post:stub_transport_leak
       ~token
       ~repo_slug:"jeong-sik/masc"
       ~endpoint_url:"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/gh"
       ~secret
       ~events:[ "push" ]
       ()
   with
   | Error (Reg.Transport_failed msg) ->
     check string "redacts token from transport error" "GitHub API request failed" msg
   | Error err -> failf "expected Transport_failed, got %s" (Reg.register_error_to_string err)
   | Ok _ -> fail "expected transport failure");
  let stub_leak ~url:_ ~headers:_ ~body:_ =
    Ok (500, Printf.sprintf {|{"message":"failed with secret %s"}|} secret)
  in
  match
    Reg.register_github_direct
      ~http_post:stub_leak
      ~token
      ~repo_slug:"jeong-sik/masc"
      ~endpoint_url:"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/gh"
      ~secret
      ~events:[ "push" ]
      ()
  with
  | Error (Reg.Remote_rejected { message; _ }) ->
    check bool "does not echo secret" false (String.contains message '9' && String.length message > 30);
    check string "falls back to generic status" "GitHub API returned HTTP 500" message
  | Error err -> failf "expected Remote_rejected, got %s" (Reg.register_error_to_string err)
  | Ok _ -> fail "expected 500 failure"
;;

let test_github_unconfirmed_creation () =
  List.iter
    (fun (status, response) ->
      let calls = ref 0 in
      let http_post ~url:_ ~headers:_ ~body:_ =
        incr calls;
        Ok (status, response)
      in
      let result =
        Reg.register_github_direct
          ~http_post
          ~token:""
          ~repo_slug:"example/project"
          ~endpoint_url:"https://example.invalid/hook"
          ~secret:""
          ~events:[ "push" ]
          ()
      in
      check int "no automatic retry" 1 !calls;
      match result with
      | Error (Reg.Github_creation_unconfirmed err) ->
        check int "preserves remote status" status err.status
      | Error err -> fail (Reg.register_error_to_string err)
      | Ok _ -> fail "a successful status without a hook ID cannot prove creation")
    [ 201, "{}"; 201, {|{"id":null}|}; 201, "[]"; 201, "truncated"; 204, "" ]
;;

let test_register_linear_direct_and_teams () =
  let scope team_id all_public_teams =
    match Reg.linear_scope ~team_id ~all_public_teams with
    | Ok scope -> scope
    | Error detail -> fail detail
  in
  let last_auth = ref None in
  let last_body = ref "" in
  let stub_teams ~url ~headers ~body:_ =
    check string "linear graphql url" "https://api.linear.app/graphql" url;
    last_auth := List.assoc_opt "Authorization" headers;
    Ok
      ( 200
      , {|{"data":{"teams":{"nodes":[{"id":"team-1","key":"ENG","name":"Engineering"}]}}}|} )
  in
  (match Reg.list_linear_teams ~http_post:stub_teams ~token:"lin_api_key12345" () with
   | Error msg -> fail msg
   | Ok teams ->
     check (option string) "lin_api_ uses raw Authorization" (Some "lin_api_key12345") !last_auth;
     check int "one team" 1 (List.length teams);
     check string "team key" "ENG" (List.hd teams).key);
  let stub_create ~url:_ ~headers ~body =
    last_auth := List.assoc_opt "Authorization" headers;
    last_body := body;
    Ok
      ( 200
      , {|{"data":{"webhookCreate":{"success":true,"webhook":{"id":"lin-wh-77","url":"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/linear","enabled":true,"label":"MASC","resourceTypes":["Issue","Comment"]}}}}|}
      )
  in
  (match
     Reg.register_linear_direct
       ~http_post:stub_create
       ~token:"oauth_tok_abcde"
       ~endpoint_url:"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/linear"
       ~secret:"lin_secret_xyz123"
       ~scope:(scope (Some "team-1") false)
       ~resource_types:[ "Issue"; "Comment" ]
       ~label:"MASC (webhook/linear)"
       ()
   with
   | Error err -> fail (Reg.register_error_to_string err)
   | Ok receipt ->
     check
       (option string)
       "OAuth token uses Bearer Authorization"
       (Some "Bearer oauth_tok_abcde")
       !last_auth;
     check string "linear remote_id" "lin-wh-77" receipt.remote_id;
     check bool "teamId included in variables" true
       (match Yojson.Safe.from_string !last_body with
        | `Assoc fields ->
          (match List.assoc_opt "variables" fields with
           | Some (`Assoc vars) ->
             (match List.assoc_opt "input" vars with
              | Some (`Assoc inp) ->
                List.assoc_opt "teamId" inp = Some (`String "team-1")
                && not (List.mem_assoc "allPublicTeams" inp)
              | Some _ | None -> false)
           | Some _ | None -> false)
        | _ -> false));
  let stub_bad_req_dup ~url:_ ~headers:_ ~body =
    let open Yojson.Safe.Util in
    let input = Yojson.Safe.from_string body |> member "variables" |> member "input" in
    check bool "all public teams" true (input |> member "allPublicTeams" |> to_bool);
    check bool "no single team" false (List.mem_assoc "teamId" (to_assoc input));
    Ok (400, {|{"errors":[{"message":"Duplicate webhook URL"}]}|})
  in
  (match
     Reg.register_linear_direct
       ~http_post:stub_bad_req_dup
       ~token:"oauth_tok_abcde"
       ~endpoint_url:"https://demo.trycloudflare.com/api/v1/lane-webhooks/webhook/linear"
       ~secret:"lin_secret_xyz123"
       ~scope:(scope None true)
       ~resource_types:[ "Issue" ]
       ~label:"MASC"
       ()
   with
   | Error (Reg.Duplicate_webhook _) -> ()
   | Error err -> failf "expected Duplicate_webhook on Linear HTTP 400, got %s" (Reg.register_error_to_string err)
   | Ok _ -> fail "expected Linear duplicate error");
  List.iter
    (fun (team_id, all_public_teams) ->
      match Reg.linear_scope ~team_id ~all_public_teams with
      | Error _ -> ()
      | Ok _ -> fail "accepted an ambiguous or missing Linear scope")
    [ Some "team-1", true; Some " ", true; Some " ", false; None, false ]
;;

let () =
  run
    "server_webhook_remote_register"
    [ ( "validation"
      , [ test_case "public HTTPS webhook URL builder" `Quick test_build_public_webhook_url
        ; test_case "GitHub slug and allowlist validation" `Quick test_validation_rules
        ] )
    ; ( "remote APIs"
      , [ test_case
            "GitHub hook registration, duplicate 422, and secret non-reflection"
            `Quick
            test_register_github_direct_success_and_errors
        ; test_case
            "GitHub creation without a usable receipt is unconfirmed"
            `Quick
            test_github_unconfirmed_creation
        ; test_case
            "Linear team listing and webhookCreate mutation"
            `Quick
            test_register_linear_direct_and_teams
        ] )
    ]
;;
