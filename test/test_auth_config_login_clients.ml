(* The [google], [github] and [slack] members of the auth configuration
   (plans C2a-5 and C2b-3, and the Slack link of 2026-12-14): how each is read
   and written back. Every case runs for each member, and one case holds all
   three at once. *)

module D = Masc_domain

type member =
  { name : string
  ; read : D.auth_config -> D.login_client option
  }

let google = { name = "google"; read = (fun cfg -> cfg.D.google) }
let github = { name = "github"; read = (fun cfg -> cfg.D.github) }
let slack = { name = "slack"; read = (fun cfg -> cfg.D.slack) }

let client_json ~client_id ~redirect_uri ~client_secret_env =
  `Assoc
    [ "client_id", `String client_id
    ; "redirect_uri", `String redirect_uri
    ; "client_secret_env", `String client_secret_env
    ]
;;

let client =
  client_json
    ~client_id:"test-client.apps.example"
    ~redirect_uri:"https://masc.example/auth/callback"
    ~client_secret_env:"MASC_CLIENT_SECRET"
;;

let with_member member value = `Assoc [ member.name, value ]

let client_with field value =
  match client with
  | `Assoc fields ->
    `Assoc (List.map (fun (name, old) -> name, if name = field then value else old) fields)
;;

let client_without field =
  match client with
  | `Assoc fields -> `Assoc (List.filter (fun (name, _) -> name <> field) fields)
;;

let client_and field value =
  match client with
  | `Assoc fields -> `Assoc (fields @ [ field, value ])
;;

let decode json = D.auth_config_of_yojson json

let refused member label json =
  match decode json with
  | Ok _ -> Alcotest.failf "%s %s: decoded" member.name label
  | Error message ->
    Alcotest.(check bool)
      (Printf.sprintf "%s %s: names the field" member.name label)
      true
      (String_util.contains_substring message (Printf.sprintf "%S" member.name))
;;

let absent member () =
  match decode (`Assoc []) with
  | Error message -> Alcotest.fail message
  | Ok cfg ->
    Alcotest.(check bool) "no member, no client" true (member.read cfg = None);
    (match D.auth_config_to_yojson cfg with
     | `Assoc fields ->
       Alcotest.(check bool) "not written" false (List.mem_assoc member.name fields)
     | _ -> Alcotest.fail "the encoder wrote something that is not an object")
;;

let read_and_written_back member () =
  match decode (with_member member client) with
  | Error message -> Alcotest.fail message
  | Ok cfg ->
    Alcotest.(check bool)
      "the three values"
      true
      (member.read cfg
       = Some
           { D.client_id = "test-client.apps.example"
           ; redirect_uri = "https://masc.example/auth/callback"
           ; client_secret = D.Client_secret_env "MASC_CLIENT_SECRET"
           });
    (* The encoder writes the client back as it was read. *)
    (match decode (D.auth_config_to_yojson cfg) with
     | Error message -> Alcotest.fail message
     | Ok back -> Alcotest.(check bool) "kept by a rewrite" true (member.read back = member.read cfg))
;;

let shape_refused member () =
  refused member "null" (with_member member `Null);
  refused member "a string" (with_member member (`String "test-client.apps.example"));
  refused member "an unknown field" (with_member member (client_and "client_secret" (`String "s")));
  refused member "a duplicate field" (with_member member (client_and "client_id" (`String "other")));
  List.iter
    (fun field ->
       refused member (field ^ " missing") (with_member member (client_without field));
       refused member (field ^ " empty") (with_member member (client_with field (`String "")));
       refused member (field ^ " a number") (with_member member (client_with field (`Int 1))))
    [ "client_id"; "redirect_uri"; "client_secret_env" ]
;;

let variable_names member () =
  let accepts name =
    match decode (with_member member (client_with "client_secret_env" (`String name))) with
    | Ok cfg ->
      Option.map (fun (client : D.login_client) -> client.client_secret) (member.read cfg)
      = Some (D.Client_secret_env name)
    | Error _ -> false
  in
  List.iter
    (fun name -> Alcotest.(check bool) ("accepts " ^ name) true (accepts name))
    [ "MASC_GOOGLE_CLIENT_SECRET"; "_secret"; "a"; "S3CRET_2" ];
  List.iter
    (fun name -> Alcotest.(check bool) ("refuses " ^ String.escaped name) false (accepts name))
    [ "2SECRET"; "MASC-SECRET"; "MASC SECRET"; "$MASC"; "MASC=x"; "M\xc3\x84SC" ]
;;

(* A member names its secret by a variable or by a file, never by both and
   never by neither. A file is an absolute path, written back as it was read. *)
let secret_file member () =
  let with_file path =
    match client_without "client_secret_env" with
    | `Assoc fields -> `Assoc (fields @ [ "client_secret_file", `String path ])
  in
  (match decode (with_member member (with_file "/etc/masc/github-client-secret")) with
   | Error message -> Alcotest.fail message
   | Ok cfg ->
     Alcotest.(check bool)
       "the file"
       true
       (Option.map (fun (client : D.login_client) -> client.client_secret) (member.read cfg)
        = Some (D.Client_secret_file "/etc/masc/github-client-secret"));
     (match decode (D.auth_config_to_yojson cfg) with
      | Error message -> Alcotest.fail message
      | Ok back -> Alcotest.(check bool) "kept by a rewrite" true (member.read back = member.read cfg)));
  let refused_naming field label json =
    refused member label json;
    match decode json with
    | Ok _ -> ()
    | Error message ->
      Alcotest.(check bool)
        (Printf.sprintf "%s %s: names %s" member.name label field)
        true
        (String_util.contains_substring message field)
  in
  refused_naming "client_secret_file" "a relative file" (with_member member (with_file "secrets/github"));
  refused_naming
    "client_secret_file"
    "a file under ~"
    (with_member member (with_file "~/github-client-secret"));
  refused_naming "client_secret_file" "an empty file" (with_member member (with_file ""));
  refused_naming
    "are both present"
    "both a variable and a file"
    (with_member member (client_and "client_secret_file" (`String "/etc/masc/github-client-secret")))
;;

(* Each member keeps its own client: one is never read as the other, and a
   rewrite keeps both. *)
let both_members () =
  let json =
    `Assoc
      [ ( "google"
        , client_json
            ~client_id:"g.apps.example"
            ~redirect_uri:"https://masc.example/auth/oidc/callback"
            ~client_secret_env:"MASC_GOOGLE_CLIENT_SECRET" )
      ; ( "github"
        , client_json
            ~client_id:"Iv1.github"
            ~redirect_uri:"https://masc.example/auth/github/callback"
            ~client_secret_env:"MASC_GITHUB_CLIENT_SECRET" )
      ; ( "slack"
        , client_json
            ~client_id:"fixture.slack"
            ~redirect_uri:"https://masc.example/auth/slack/link/callback"
            ~client_secret_env:"MASC_SLACK_CLIENT_SECRET" )
      ]
  in
  match decode json with
  | Error message -> Alcotest.fail message
  | Ok cfg ->
    let id member cfg = Option.map (fun (client : D.login_client) -> client.client_id) (member.read cfg) in
    Alcotest.(check (option string)) "google" (Some "g.apps.example") (id google cfg);
    Alcotest.(check (option string)) "github" (Some "Iv1.github") (id github cfg);
    Alcotest.(check (option string)) "slack" (Some "fixture.slack") (id slack cfg);
    (match decode (D.auth_config_to_yojson cfg) with
     | Error message -> Alcotest.fail message
     | Ok back ->
       Alcotest.(check bool) "google kept" true (back.D.google = cfg.D.google);
       Alcotest.(check bool) "github kept" true (back.D.github = cfg.D.github);
       Alcotest.(check bool) "slack kept" true (back.D.slack = cfg.D.slack))
;;

let cases member =
  ( member.name
  , [ Alcotest.test_case "absent" `Quick (absent member)
    ; Alcotest.test_case "read and written back" `Quick (read_and_written_back member)
    ; Alcotest.test_case "shape refused" `Quick (shape_refused member)
    ; Alcotest.test_case "variable names" `Quick (variable_names member)
    ; Alcotest.test_case "secret file" `Quick (secret_file member)
    ] )
;;

let () =
  Alcotest.run
    "auth_config_login_clients"
    [ cases google
    ; cases github
    ; cases slack
    ; "all", [ Alcotest.test_case "all members" `Quick both_members ]
    ]
;;
