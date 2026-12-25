(** What [Exec_policy_log_sanitize.sanitize_parts] hides in a logged command.

    The IR path splits a command into words before this runs, so the match
    cannot lean on the whole-command marker check: every [key=value] word
    and every word after a sensitive flag is judged on its own. Each case
    below is a shape that used to reach the log in clear. *)

let check_hidden name parts secret =
  let logged = Exec_policy_log_sanitize.sanitize_parts parts in
  Alcotest.(check bool)
    (Printf.sprintf "%s hides %s" name secret)
    false
    (String_util.contains_substring logged secret)
;;

let uppercase_assignment_redacts () =
  check_hidden "uppercase TOKEN=" [ "deploy"; "TOKEN=opaque-hunter2" ] "opaque-hunter2";
  check_hidden "mixed-case Password=" [ "run"; "Password=s3cr3t" ] "s3cr3t"
;;

let lowercase_assignment_still_redacts () =
  let logged = Exec_policy_log_sanitize.sanitize_parts [ "run"; "token=abc123" ] in
  Alcotest.(check string) "prefix kept, value masked" "run token=[REDACTED]" logged
;;

let secret_flags_mask_the_next_word () =
  check_hidden "--secret" [ "deploy"; "--secret"; "abc123" ] "abc123";
  check_hidden "--apikey" [ "deploy"; "--apikey"; "abc123" ] "abc123";
  check_hidden "--client-secret" [ "deploy"; "--client-secret"; "abc123" ] "abc123"
;;

let named_secret_flags_mask_the_next_word () =
  let check name expected words =
    Alcotest.(check string) name expected (Exec_policy_log_sanitize.sanitize_parts words)
  in
  List.iter
    (fun flag ->
       check flag ("tool " ^ flag ^ " [REDACTED] run1") [ "tool"; flag; "abc123"; "run1" ])
    [ "--db-password"; "--access-token"; "--github-token"; "--DB-Password"; "--password" ];
  List.iter
    (fun flag -> check flag ("tool " ^ flag ^ " run1") [ "tool"; flag; "run1" ])
    [ "--no-password"; "--ask-password"; "--password-file"; "--token-count" ];
  check "a flag that stands where a value does"
    "tool --with-token [REDACTED] [REDACTED] run1"
    [ "tool"; "--with-token"; "--password"; "abc123"; "run1" ]
;;

(* The server log masks the line it writes once more, and knows a value by the word
   in front of it. Hiding that word must not leave the value in view. *)
let a_hidden_word_still_hides_what_it_opens () =
  let check name expected words =
    Alcotest.(check string) name expected (Exec_policy_log_sanitize.sanitize_parts words)
  in
  List.iter
    (fun flag ->
       check
         (flag ^ " Bearer")
         ("tool " ^ flag ^ " [REDACTED] [REDACTED] run1")
         [ "tool"; flag; "Bearer"; "abc123def456"; "run1" ])
    [ "--with-token"; "--db-password"; "--token" ];
  check "a header name hides the rest of the line"
    "tool --with-token [REDACTED] [REDACTED]"
    [ "tool"; "--with-token"; "Cookie:"; "a=abc123;"; "b=def456" ];
  check "a header that holds its value opens nothing"
    "tool --with-token [REDACTED] run1"
    [ "tool"; "--with-token"; "Cookie: a=abc123"; "run1" ];
  List.iter
    (fun (flag, header) ->
       check
         (header ^ " after " ^ flag)
         ("tool " ^ flag ^ " [REDACTED] [REDACTED]")
         [ "tool"; flag; header; "abc123def456"; "run1" ])
    [ "--with-token", "Authorization: Bearer"
    ; "--db-password", "Authorization: Basic"
    ; "--with-token", "proxy-authorization:Bearer "
    ; "--with-token", "X-Auth-Token: Bearer"
    ; "--db-password", "x-api-key:basic"
    ; "--with-token", "Cookie: a=v1;"
    ; "--with-token", "Authorization: Digest username=u1,"
    ];
  check "a header that holds its credentials opens nothing"
    "tool --with-token [REDACTED] run1"
    [ "tool"; "--with-token"; "Authorization: Bearer abc123def456"; "run1" ];
  check "a header that holds a value and no scheme opens nothing"
    "tool --with-token [REDACTED] run1"
    [ "tool"; "--with-token"; "X-Auth-Token: abc123def456"; "run1" ];
  check "a cookie that is no value of a flag leaves the next word"
    "curl -H Cookie: [REDACTED] run1"
    [ "curl"; "-H"; "Cookie: a=v1;"; "run1" ];
  check "a header that is no value of a flag leaves the next word"
    "tool -H Authorization: [REDACTED] run1"
    [ "tool"; "-H"; "Authorization: abc123def456"; "run1" ];
  check "an empty word does not end what [Bearer] opens"
    "tool --with-token [REDACTED]  [REDACTED] run1"
    [ "tool"; "--with-token"; "Bearer"; ""; "abc123def456"; "run1" ];
  check "a header in the next word hides its own value only"
    "tool --token [REDACTED] Cookie: [REDACTED] run1"
    [ "tool"; "--token"; "v1"; "Cookie: abc"; "run1" ];
  check "a URL in the next word stays"
    "tool --token [REDACTED] https://[REDACTED]@host.example/path run1"
    [ "tool"; "--token"; "v1"; "https" ^ "://user:v2@host.example/path"; "run1" ];
  check "a flag after [Bearer] hides its own value"
    "tool --with-token [REDACTED] --password [REDACTED] run1"
    [ "tool"; "--with-token"; "Bearer"; "--password"; "abc123"; "run1" ]
;;

let a_secret_split_over_words_is_hidden () =
  let check name expected words =
    Alcotest.(check string) name expected (Exec_policy_log_sanitize.sanitize_parts words)
  in
  let dashes = "-----" in
  let first = dashes ^ "BEGIN" and last = "KEY" ^ dashes in
  let key = [ first; "RSA"; "PRIVATE"; last; "fake1"; "fake2" ] in
  let footer = [ dashes ^ "END"; "RSA"; "PRIVATE"; last ] in
  check "a key is hidden up to its END line"
    "tool --with-token [REDACTED] run1"
    ([ "tool"; "--with-token" ] @ key @ footer @ [ "run1" ]);
  check "a flag behind the key hides its own value"
    "tool --with-token [REDACTED] --password [REDACTED] run1"
    ([ "tool"; "--with-token" ] @ key @ footer @ [ "--password"; "fake3"; "run1" ]);
  check "a key with no END line hides the rest"
    "tool --db-password [REDACTED]"
    ([ "tool"; "--db-password" ] @ key @ [ "run1" ]);
  check "a header name inside the key hides the rest"
    "tool --with-token [REDACTED]"
    ([ "tool"; "--with-token" ] @ key @ [ "Cookie:" ] @ footer @ [ "run1" ]);
  check "a BEGIN line in one word opens the key too"
    "tool --with-token [REDACTED] run1"
    ([ "tool"; "--with-token"; dashes ^ "BEGIN PRIVATE " ^ last; "fake1" ]
     @ footer
     @ [ "run1" ]);
  check "a public key opens nothing"
    "tool --with-token [REDACTED] PUBLIC KEY----- run1"
    [ "tool"; "--with-token"; first; "PUBLIC"; last; "run1" ];
  List.iter
    (fun words ->
       check
         ("a header with its colon apart: " ^ String.concat "|" words)
         "tool --with-token [REDACTED]"
         ([ "tool"; "--with-token" ] @ words @ [ "run1" ]))
    [ [ "Cookie"; ":"; "a=fake1" ]
    ; [ "X-Api-Key"; ":fake1" ]
    ; [ "Authorization"; ""; ":"; "Basic"; "fake1" ]
    ];
  check "a header name that no colon follows opens nothing"
    "tool --with-token [REDACTED] run1"
    [ "tool"; "--with-token"; "Cookie"; "run1" ];
  List.iter
    (fun scheme ->
       check
         ("a header that names its scheme only: " ^ scheme)
         "tool --with-token [REDACTED] [REDACTED]"
         [ "tool"; "--with-token"; "X-Auth-Token: " ^ scheme; "fake1"; "run1" ])
    [ "Negotiate"; "NTLM"; "SCRAM-SHA-256" ];
  check "a split header that is no value of a flag leaves the rest"
    "tool Cookie : a=fake1 run1"
    [ "tool"; "Cookie"; ":"; "a=fake1"; "run1" ];
  check "a split BEGIN line that is no value of a flag leaves the rest"
    "tool -----BEGIN RSA PRIVATE KEY----- fake1 fake2 run1"
    ([ "tool" ] @ key @ [ "run1" ]);
  check "a split BEGIN line behind the value of a flag leaves the rest"
    "tool --with-token [REDACTED] -----BEGIN RSA PRIVATE KEY----- fake1 fake2 run1"
    ([ "tool"; "--with-token"; "fake3" ] @ key @ [ "run1" ]);
  check "a colon behind another value opens nothing"
    "tool --with-token [REDACTED] : run1"
    [ "tool"; "--with-token"; "fake1"; ":"; "run1" ]
;;

let check_behind_a_flag name ~expected words =
  Alcotest.(check string)
    name
    ("tool --with-token " ^ expected)
    (Exec_policy_log_sanitize.sanitize_parts ("tool" :: "--with-token" :: words))
;;

let a_header_that_goes_on_in_the_next_word_is_hidden () =
  List.iter
    (fun words ->
       check_behind_a_flag (String.concat "|" words) ~expected:"[REDACTED]"
         (words @ [ "run1" ]))
    [ [ "Cookie: a=fake1"; "; b=fake2" ]
    ; [ "Cookie: a=fake1"; ";"; "b=fake2" ]
    ; [ "Cookie: a=fake1"; ""; ";b=fake2" ]
    ; [ "X-Auth-Token: fake1"; ", fake2" ]
    ];
  check_behind_a_flag "a plain word behind a whole header stays"
    ~expected:"[REDACTED] run1" [ "Cookie: a=fake1"; "run1" ];
  check_behind_a_flag "a value that is no header opens nothing"
    ~expected:"[REDACTED] ;run1" [ "fake1"; ";run1" ]
;;

let an_aws_signature_split_over_words_is_hidden () =
  let header = "Authorization: AWS4-HMAC-SHA256 Credential=fake1" in
  check_behind_a_flag "the signature is hidden"
    ~expected:"[REDACTED]" [ header; "SignedHeaders=host"; "Signature=fake2"; "run1" ];
  check_behind_a_flag "a plain word behind the header stays"
    ~expected:"[REDACTED] run1" [ header; "run1" ];
  check_behind_a_flag "the same word behind another header stays"
    ~expected:"[REDACTED] Signature=run1" [ "Cookie: a=fake1"; "Signature=run1" ]
;;

let a_line_end_behind_a_header_does_not_end_it () =
  List.iter
    (fun header ->
       check_behind_a_flag (String.escaped header) ~expected:"[REDACTED] [REDACTED]"
         [ header; "b=fake2"; "run1" ])
    [ "Cookie: a=fake1;\n"; "Cookie: a=fake1; \r\n"; "X-Auth-Token: Bearer\n" ]
;;

let equals_form_secret_flags_redact () =
  (* The IR path hands [--secret=abc] over as one literal word, so the
     whole-word flag check never sees it: the assignment markers must. *)
  check_hidden "--secret=" [ "deploy"; "--secret=abc123" ] "abc123";
  check_hidden "--apikey=" [ "deploy"; "--apikey=abc123" ] "abc123";
  check_hidden "--client-secret=" [ "deploy"; "--client-secret=abc123" ] "abc123";
  check_hidden "--SECRET=" [ "deploy"; "--SECRET=abc123" ] "abc123";
  let logged =
    Exec_policy_log_sanitize.sanitize_parts [ "deploy"; "--secret=abc123" ]
  in
  Alcotest.(check string)
    "flag prefix kept, value masked"
    "deploy --secret=[REDACTED]"
    logged
;;

let a_script_word_is_read_as_a_command () =
  Alcotest.(check string) "the script of a shell"
    "bash -c tool --password [REDACTED] && run1"
    (Exec_policy_log_sanitize.sanitize_parts
       [ "bash"; "-c"; "tool --password abc123 && run1" ])
;;

let innocent_words_pass_through () =
  let logged =
    Exec_policy_log_sanitize.sanitize_parts [ "ls"; "-la"; "/tmp/scratch" ]
  in
  Alcotest.(check string) "unchanged" "ls -la /tmp/scratch" logged
;;

let aws_assignments_redact_through_typed_commands () =
  let bin =
    match Masc_exec.Exec_program.of_string "env" with
    | Ok bin -> bin
    | Error _ -> Alcotest.fail "env is a nonempty executable"
  in
  List.iter
    (fun (key, value) ->
      let args = [ key ^ "=" ^ value; "AWS_REGION=us-east-1"; "deploy" ] in
      let command = String.concat " " ("env" :: args) in
      let ir = Masc_exec.Shell_ir.Simple
        { bin
        ; args = List.map
            (fun value -> Masc_exec.Shell_ir.Lit (value, Masc_exec.Shell_ir.default_meta))
            args
        ; env = []
        ; cwd = None
        ; redirects = []
        ; sandbox = Masc_exec.Sandbox_target.host ()
        }
      in
      let logged =
        Exec_policy_log_sanitize.sanitize_command_for_log_of_ir
          ~fallback_cmd:command ir
      in
      Alcotest.(check string) (key ^ " retains its name and the remaining command")
        ("env " ^ key ^ "=[REDACTED] AWS_REGION=us-east-1 deploy") logged)
    [ "AWS_SECRET_ACCESS_KEY", "opaque-access-secret"
    ; "AWS_ACCESS_KEY_ID", "opaque-access-id"
    ; "AWS_ACCESS_KEY", "opaque-access-key"
    ; "aws_SeCrEt_AcCeSs_KeY", "opaque-mixed-case"
    ; "OPENAI_API_KEY", "opaque-openai-value"
    ; "ANTHROPIC_API_KEY", "opaque-anthropic-value"
    ; "openai_ApI_kEy", "opaque-mixed-api-value"
    ; "AWS_BEARER_TOKEN_BEDROCK", "opaque-bedrock-value"
    ; "aws_BeArEr_ToKeN_bEdRoCk", "opaque-mixed-bedrock-value"
    ];
  Alcotest.(check string) "ordinary AWS configuration is not a credential"
    "env AWS_PROFILE=production AWS_REGION=us-east-1 deploy"
    (Exec_policy_log_sanitize.sanitize_parts
       [ "env"; "AWS_PROFILE=production"; "AWS_REGION=us-east-1"; "deploy" ])
;;

let url_userinfo_is_redacted_whole () =
  Alcotest.(check string) "userinfo masked, host kept"
    "git clone https://[REDACTED]@host.example/repo.git"
    (Exec_policy_log_sanitize.sanitize_parts
       [ "git"; "clone"; "https://user:pa@ss@host.example/repo.git" ]);
  Alcotest.(check string) "a scheme other than http is masked too"
    "psql postgres://[REDACTED]@db.example:5432/app"
    (Exec_policy_log_sanitize.sanitize_parts
       [ "psql"; "postgres://user:pw@db.example:5432/app" ])
;;

let at_sign_outside_the_authority_is_not_userinfo () =
  Alcotest.(check string) "@ in the query is kept"
    "curl https://host.example?next=a@b"
    (Exec_policy_log_sanitize.sanitize_parts
       [ "curl"; "https://host.example?next=a@b" ])
;;

let structural_secret_tokens_redact_without_flag_markers () =
  let ghp = "ghp_" ^ "16C7e42F292c6912E7710c838347Ae178B4a" in
  let akia = "AKIA" ^ "IOSFODNN7EXAMPLE" in
  let sk = "sk-" ^ "proj-secretvalue12345" in
  check_hidden "bare sk- in parts" [ "curl"; "-d"; sk ] "secretvalue12345";
  check_hidden "bare ghp_ in parts" [ "curl"; "-d"; ghp ] "16C7e42F292c6912";
  check_hidden "bare AKIA in parts" [ "aws"; akia ] "IOSFODNN7EXAMPLE";
  let logged_cmd =
    Exec_policy_log_sanitize.sanitize_command_for_log_of_ir
      ~fallback_cmd:("curl -H 'Authorization: Basic dXNlcjpwYXNz' " ^ sk)
      (Masc_exec.Shell_ir.Pipeline [])
  in
  Alcotest.(check bool) "basic auth hidden in fallback cmd" false
    (String_util.contains_substring logged_cmd "dXNlcjpwYXNz");
  Alcotest.(check bool) "sk hidden in fallback cmd" false
    (String_util.contains_substring logged_cmd "secretvalue12345");
  Alcotest.(check string) "task-1234 and ASIA/SEOUL preserved"
    "echo task-1234 ASIA/SEOUL"
    (Exec_policy_log_sanitize.sanitize_parts [ "echo"; "task-1234"; "ASIA/SEOUL" ])
;;

let fallback_raw_command_and_npm_authtoken_redact () =
  let empty_ir = Masc_exec.Shell_ir.Pipeline [] in
  Alcotest.(check string) "blank fallback command renders [EMPTY]" "[EMPTY]"
    (Exec_policy_log_sanitize.sanitize_command_for_log_of_ir
       ~fallback_cmd:"   " empty_ir);
  Alcotest.(check string) "flag marker in fallback command redacts whole command"
    "[REDACTED]"
    (Exec_policy_log_sanitize.sanitize_command_for_log_of_ir
       ~fallback_cmd:"deploy --Token opaque-secret" empty_ir);
  Alcotest.(check string) "assignment marker in fallback command redacts whole command"
    "[REDACTED]"
    (Exec_policy_log_sanitize.sanitize_command_for_log_of_ir
       ~fallback_cmd:"env PASSWORD=hunter2 run" empty_ir);
  Alcotest.(check string) "npm :_authToken= preserves marker prefix"
    "npm config set //registry.npmjs.org/:_authToken=[REDACTED]"
    (Exec_policy_log_sanitize.sanitize_parts
       [ "npm"; "config"; "set"; "//registry.npmjs.org/:_authToken=opaque-npm-token" ])
;;

let () =
  Alcotest.run
    "exec_policy_log_sanitize"
    [ ( "sanitize_parts"
      , [ Alcotest.test_case "uppercase assignment redacts" `Quick
            uppercase_assignment_redacts
        ; Alcotest.test_case "lowercase assignment still redacts" `Quick
            lowercase_assignment_still_redacts
        ; Alcotest.test_case "secret flags mask the next word" `Quick
            secret_flags_mask_the_next_word
        ; Alcotest.test_case "a flag named after a secret masks the next word" `Quick
            named_secret_flags_mask_the_next_word
        ; Alcotest.test_case "a hidden word still hides what it opens" `Quick
            a_hidden_word_still_hides_what_it_opens
        ; Alcotest.test_case "a secret split over words is hidden" `Quick
            a_secret_split_over_words_is_hidden
        ; Alcotest.test_case "a header that goes on in the next word is hidden" `Quick
            a_header_that_goes_on_in_the_next_word_is_hidden
        ; Alcotest.test_case "an AWS signature split over words is hidden" `Quick
            an_aws_signature_split_over_words_is_hidden
        ; Alcotest.test_case "a line end behind a header does not end it" `Quick
            a_line_end_behind_a_header_does_not_end_it
        ; Alcotest.test_case "equals-form secret flags redact" `Quick
            equals_form_secret_flags_redact
        ; Alcotest.test_case "AWS assignments redact through typed commands" `Quick
            aws_assignments_redact_through_typed_commands
        ; Alcotest.test_case "a script word is read as a command" `Quick
            a_script_word_is_read_as_a_command
        ; Alcotest.test_case "innocent words pass through" `Quick
            innocent_words_pass_through
        ; Alcotest.test_case "URL userinfo is redacted whole" `Quick
            url_userinfo_is_redacted_whole
        ; Alcotest.test_case "@ outside the authority is not userinfo" `Quick
            at_sign_outside_the_authority_is_not_userinfo
        ; Alcotest.test_case "structural secret tokens redact without flag markers" `Quick
            structural_secret_tokens_redact_without_flag_markers
        ; Alcotest.test_case "fallback raw command and npm authtoken redact" `Quick
            fallback_raw_command_and_npm_authtoken_redact
        ] )
    ]
;;
