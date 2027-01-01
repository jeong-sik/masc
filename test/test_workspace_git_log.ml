module D = Server_routes_http_routes_workspace.For_testing_diff

let log_row hash at author subject =
  String.concat "\000" [ hash; at; author; subject ]

let reads lines =
  match Server_git_log.response lines with
  | Error reason -> Alcotest.fail reason
  | Ok body ->
    let open Yojson.Safe.Util in
    Alcotest.(check bool) "the history was read" true (member "ok" body |> to_bool);
    member "commits" body |> to_list

let test_log_fields () =
  Alcotest.(check int) "no records" 0 (List.length (reads []));
  let newest = log_row "abc1234" "1787000000" "Alpha\tBeta" "a\tb" in
  let oldest = log_row "1234" "0" "early" "" in
  match reads [ newest; oldest ] with
  | [ first; last ] ->
    let open Yojson.Safe.Util in
    Alcotest.(check string) "author" "Alpha\tBeta" (member "author" first |> to_string);
    Alcotest.(check string) "subject" "a\tb" (member "subject" first |> to_string);
    Alcotest.(check int) "milliseconds" 1_787_000_000_000 (member "timestamp_ms" first |> to_int);
    Alcotest.(check string) "oldest last" "1234" (member "hash" last |> to_string);
    Alcotest.(check int) "epoch" 0 (member "timestamp_ms" last |> to_int);
    Alcotest.(check string) "empty subject" "" (member "subject" last |> to_string)
  | _ -> Alcotest.fail "a commit went missing"

let test_log_preserves_failure () =
  let row = log_row "abc1234" in
  let first = row "1787000000" "alpha" "first" and last = log_row "bbbb" "5" "beta" "last" in
  List.iter (fun bad ->
      List.iter (fun lines ->
          Alcotest.(check bool) "no empty or partial success" true
            (Result.is_error (Server_git_log.response lines)))
        [ [ bad ]; [ first; bad; last ]; [ first; bad ] ])
    [ ""; "abc1234\0001787000000\000alpha"; first ^ "\000extra"
    ; log_row "none" "1" "alpha" "bad identifier"
    ; row "2026-08-25" "alpha" "date"; row "0x10" "alpha" "hex"
    ; row (string_of_int max_int) "alpha" "would overflow"; row "1" "alpha" "\255"
    ]

(* Both Git changes routes answer through [Server_git_status_json.snapshot]. *)
let change : Repo_git.status_file =
  { path = "lib/a.ml"; staged = false; unstaged = true; untracked = false
  ; conflicted = false }

let scopes =
  [ "project", `Assoc [ ("kind", `String "project") ]
  ; ( "repository"
    , `Assoc [ ("kind", `String "repository"); ("repository_id", `String "masc") ] )
  ]

let test_every_branch_state_decodes_in_every_scope () =
  List.iter
    (fun (scope_name, scope) ->
      let check label branch expected_branch =
        let snapshot =
          Server_git_status_json.snapshot ~scope ~branch ~changes:[ change ]
        in
        let open Yojson.Safe.Util in
        Alcotest.(check int) (scope_name ^ "/" ^ label ^ " total") 1
          (snapshot |> member "total" |> to_int);
        Alcotest.(check string) (scope_name ^ "/" ^ label ^ " branch")
          (Yojson.Safe.to_string expected_branch)
          (Yojson.Safe.to_string (snapshot |> member "branch"))
      in
      check "detached" Repo_git.Detached
        (`Assoc [ "head", `Null; "upstream", `Null ]);
      check "no upstream"
        (Repo_git.On_branch { name = "main"; upstream = No_upstream })
        (`Assoc [ "head", `String "main"; "upstream", `Null ]);
      check "gone upstream"
        (Repo_git.On_branch { name = "main"; upstream = Upstream_gone "origin/main" })
        (`Assoc
          [ "head", `String "main"
          ; "upstream", `Assoc [ "name", `String "origin/main"; "ahead", `Null; "behind", `Null ]
          ]);
      check "tracking"
        (Repo_git.On_branch
           { name = "feat/x"
           ; upstream = Tracking { upstream = "origin/feat/x"; ahead = 2; behind = 1 }
           })
        (`Assoc
          [ "head", `String "feat/x"
          ; "upstream", `Assoc [ "name", `String "origin/feat/x"; "ahead", `Int 2; "behind", `Int 1 ]
          ]))
    scopes

let args ?base_ref ?commit () = D.git_args_of_params ~base_ref ~commit

let test_commit_names_are_lowercase_hex_of_a_usable_length () =
  List.iter
    (fun (label, value, expected) ->
      Alcotest.(check bool) label expected (D.valid_commit_hash value))
    [ "short abbreviation", "abc1234", true
    ; "four digits", "abcd", true
    ; "a SHA-1 name", String.make 40 'a', true
    ; "a SHA-256 name", String.make 64 '0', true
    ; "three digits are too ambiguous", "abc", false
    ; "past a SHA-256 name", String.make 65 'a', false
    ; "uppercase", "ABCD1234", false
    ; "a revision expression", "abcd1234^", false
    ; "an option", "--output=x", false
    ; "a branch name", "main", false
    ; "empty", "", false
    ]

let test_diff_query_refuses_what_it_cannot_place () =
  Alcotest.(check bool) "commit with base_ref is refused" true
    (Result.is_error (args ~base_ref:"HEAD" ~commit:"abc1234" ()));
  Alcotest.(check bool) "an invalid commit is refused" true
    (Result.is_error (args ~commit:"HEAD~1" ()));
  Alcotest.(check bool) "an option-shaped base_ref is refused" true
    (Result.is_error (args ~base_ref:"-L1,9" ()))

let () =
  Alcotest.run "workspace-git-log"
    [ ( "rows"
      , [ Alcotest.test_case "file history keeps tabs and epoch zero" `Quick test_log_fields
        ; Alcotest.test_case "an unreadable commit refuses the history" `Quick test_log_preserves_failure
        ] )
    ; ( "git changes snapshot"
      , [ Alcotest.test_case "every branch state decodes in every scope" `Quick
            test_every_branch_state_decodes_in_every_scope
        ] )
    ; ( "diff query"
      , [ Alcotest.test_case "commit names are lowercase hex" `Quick
            test_commit_names_are_lowercase_hex_of_a_usable_length
        ; Alcotest.test_case "refuses what it cannot place" `Quick
            test_diff_query_refuses_what_it_cannot_place
        ] )
    ]
