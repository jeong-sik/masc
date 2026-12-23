open Alcotest

module Policy = Masc.Keeper_tool_approval_policy
module Descriptor = Masc.Keeper_tool_descriptor

let asks ~tool_name ~input =
  match Policy.verdict_for ~identity_tool_index:Masc.Keeper_identity_tool_index.empty ~tool_name ~input with
  | Policy.Ask _ -> true
  | Policy.Run -> false

let because ~tool_name ~input =
  match
    Policy.verdict_for ~identity_tool_index:Masc.Keeper_identity_tool_index.empty ~tool_name ~input
  with
  | Policy.Ask { because } -> because
  | Policy.Run -> fail (tool_name ^ " ran; only an Ask carries a reason")

let no_input = `Assoc []

(* The catalogue itself, not a fixture. What matters is how the policy splits
   the tools a keeper actually has: a rule that reads well but puts Read on
   the asking side would make an operator stop reading the questions. *)
let test_the_split_over_the_real_catalogue () =
  let asked, ran =
    List.concat_map Descriptor.public_names_of_descriptor Descriptor.public_descriptors
    |> List.partition (fun tool_name -> asks ~tool_name ~input:no_input)
  in
  check (slist string String.compare) "public tools requiring this chat approval hook"
    [] asked;
  (* This is the chat hook's split, not a proof that every Run is a read or
     already authorized by its executor. BrowserTabs/Read declare readonly;
     the other Browser descriptors declare ordered mutations without
     leaves_masc. Their handlers still validate lane, client and action
     context. Execute delegates to its execution Gate; Write/Edit delegate to
     their own resolved filesystem authorization. *)
  check (slist string String.compare) "public tools with no additional chat approval"
    [ "Execute"; "Edit"; "Write"; "Grep"; "Read"; "WebFetch"; "WebSearch"
    ; "BrowserTabs"; "BrowserRead"; "BrowserSession"; "BrowserGoto"
    ; "BrowserAct"; "BrowserInteract" ] ran

let test_reading_is_never_asked_about () =
  (* Reading to answer a question is the bulk of what a keeper does. *)
  check bool "reading a file" false
    (asks ~tool_name:"Read" ~input:(`Assoc [ "file_path", `String "a.ml" ]))

let test_writes_and_execute_delegate () =
  check bool "editing delegates to its resolved filesystem boundary" false
    (asks ~tool_name:"Edit" ~input:(`Assoc [ "file_path", `String "a.ml" ]));
  check bool "writing delegates to its resolved filesystem boundary" false
    (asks ~tool_name:"Write" ~input:(`Assoc [ "file_path", `String "a.ml" ]));
  check bool "running a program delegates to its execution Gate" false
    (asks ~tool_name:"Execute" ~input:(`Assoc [ "argv", `List [ `String "rm" ] ]))

let test_execute_delegates_whatever_its_input () =
  let cases =
    [ `Assoc [ "argv", `List [ `String "ls" ]; "cwd", `String "." ]
    ; `Assoc [ "argv", `List [ `String "rg"; `String "--pre=program"; `String "needle" ] ]
    ; `Assoc [ "command", `String "ls > listing.txt" ] ] in
  List.iter (fun input ->
      List.iter (fun tool_name ->
          check bool "one execution permission authority" false
            (asks ~tool_name ~input))
        [ "Execute"; "tool_execute" ]) cases

let test_an_unclassifiable_tool_is_asked_about () =
  (* An unknown tool is not a safe tool. If it ran unasked, "no descriptor"
     would be the quietest way past the gate. *)
  check bool "a tool no descriptor claims" true
    (asks ~tool_name:"not-a-real-tool" ~input:no_input);
  check string "and the reason names the gap"
    "no descriptor declares what this tool does"
    (because ~tool_name:"not-a-real-tool" ~input:no_input)

let test_the_question_names_the_call () =
  (* Same argument the chat surfaces already show for a tool call, so the
     prompt and the row above it agree on what the call is. *)
  check string "a file the call would change" "Run Edit on lib/a.ml?"
    (Policy.question_for ~redact_text:Fun.id ~tool_name:"Edit"
       ~input:(`Assoc [ "file_path", `String "lib/a.ml" ]));
  check string "a command it would run" "Run Execute on rm -rf build?"
    (Policy.question_for ~redact_text:Fun.id ~tool_name:"Execute"
       ~input:(`Assoc [ "command", `String "rm -rf build" ]));
  check string "and a call with no argument to name is still asked"
    "Run Execute?"
    (Policy.question_for ~redact_text:Fun.id ~tool_name:"Execute" ~input:no_input)

(* The question shows 72 bytes of the command. Cut first, the URL starts at
   "//" without its scheme and the known value loses its end, and neither is
   recognized any more. *)
let test_a_shortened_question_keeps_no_secret () =
  let question ~redact_text command =
    Policy.question_for ~redact_text ~tool_name:"Execute"
      ~input:(`Assoc [ "command", `String command ])
  in
  check string "a password in a URL"
    "Run Execute on …/example-org/service.git?"
    (question ~redact_text:Masc.Observability_redact.redact_text
       "cd /srv/work && git clone --depth 1 https://deploy:fixture-pw@github.com/example-org/service.git");
  let known = "known-value-of-this-keeper" in
  let mask text =
    String.split_on_char ' ' text
    |> List.map (fun word -> if String.equal word known then "[REDACTED]" else word)
    |> String.concat " "
  in
  check string "a known value that crosses the cut"
    ("Run Execute on " ^ String.make 50 'a' ^ " [REDACTED]?")
    (question ~redact_text:mask (String.make 50 'a' ^ " " ^ known))
;;

(* What an operator reads of a command: the arguments as the card shows them.
   All values are made up. *)
let shown ?(redact_text = Masc.Observability_redact.redact_text) input =
  Yojson.Safe.to_string (Policy.redact_input ~redact_text input)

let shown_command command =
  match Policy.redact_input ~redact_text:Fun.id (`Assoc [ "command", `String command ]) with
  | `Assoc [ ("command", `String text) ] -> text
  | _ -> fail "the command keeps its place"

let test_a_command_shows_no_secret_value () =
  List.iter
    (fun (command, expected) -> check string command expected (shown_command command))
    [ "deploy apply --password Hunter2 --force", "deploy apply --password [REDACTED] --force"
    ; "deploy apply --password=Hunter2 --force", "deploy apply --password=[REDACTED] --force"
    ; "deploy --password \\\n Hunter2 --force", "deploy --password \\\n [REDACTED] --force"
    ; "AWS_SECRET_ACCESS_KEY=Fake/0 aws s3 ls", "AWS_SECRET_ACCESS_KEY=[REDACTED] aws s3 ls"
    ; "export DB_PASSPHRASE='abc' && run", "export DB_PASSPHRASE='[REDACTED]' && run"
    ; "sh -c \"deploy --password \\\"ab\\\" now\"", "sh -c \"deploy --password \\\"[REDACTED]\\\" now\""
    ; "# the service's key\ndeploy --password 'abc'", "# the service's key\ndeploy --password '[REDACTED]'"
    ; "mount -o username=u,password=p,uid=1 a b", "mount -o username=u,password=[REDACTED],uid=1 a b"
    ; "docker run --env=API_TOKEN=abc img", "docker run --env=API_TOKEN=[REDACTED] img"
    ];
  check string "the question"
    "Run Execute on deploy apply --password [REDACTED] --force?"
    (Policy.question_for ~redact_text:Fun.id ~tool_name:"Execute"
       ~input:(`Assoc [ "command", `String "deploy apply --password Hunter2 --force" ]));
  check string "a list of arguments"
    {|{"argv":["ssh","deploy","--password","[REDACTED]","--token=[REDACTED]","--password","a; run","--force"]}|}
    (shown
       (`Assoc
          [ "argv"
          , `List
              (List.map
                 (fun arg -> `String arg)
                 [ "ssh"; "deploy"; "--password"; "ab"; "--token=ab"; "--password"; "a; run"; "--force" ])
          ]));
  check string "the preview of a call the Gate holds"
    {|{"command":"deploy --password [REDACTED]"}|}
    (Masc.Keeper_approval_queue_projection.input_preview_of_json
       (`Assoc [ "command", `String "deploy --password Hunter2" ]));
  let preview command =
    Masc.Keeper_approval_queue_projection.input_preview_of_json
      (`Assoc [ "command", `String command ])
  in
  check string "the preview of a key"
    {|{"command":"export PRIVATE_KEY=[REDACTED]\nmake"}|}
    (preview
       (String.concat "PRIVATE KEY-----"
          [ "export PRIVATE_KEY=-----BEGIN "; "\n" ^ String.make 64 'A' ^ "\n-----END "; "\nmake" ]));
  let cut = preview (String.make 175 'a' ^ " --password " ^ String.make 40 'z') in
  check bool "a value on the edge of the preview" false (String.contains cut 'z')

let test_a_command_shows_what_is_no_secret () =
  List.iter
    (fun command -> check string command command (shown_command command))
    [ "deploy --password-file /run/p --token-count 5 --max-tokens=5"
    ; "pg_dump --no-password mydb"
    ; "deploy --password --force"
    ; "deploy --password \"$PASS\" now"
    ; "TOKEN=$(gh auth token) gh pr list"
    ; "ansible-playbook --ask-vault-password site.yml"
    ; "docker build --secret id=key,src=/run/key ."
    ; "ls -la --color=auto a=b"
    ];
  check string "other text is not read as a command" {|{"content":"token=abc"}|}
    (shown (`Assoc [ "content", `String "token=abc" ]))

(* A mask that covered these would let a call hide what it runs. *)
let test_a_mask_hides_no_code () =
  List.iter
    (fun (command, expected) -> check string command expected (shown_command command))
    [ "TOKEN=abc;rm -r x", "TOKEN=[REDACTED];rm -r x"
    ; "x --password abc`rm x` y", "x --password [REDACTED]`rm x` y"
    ];
  List.iter
    (fun command -> check string command command (shown_command command))
    [ "deploy --password\nrm -r x"
    ; "deploy --password \\\r\nrm -r x"
    ; "# needs --password \\\nrm -r x"
    ; "# use --password '\nrm -r x\n# end'"
    ; "A=--password rm -r x"
    ; "A=\"b \"--password rm -r x"
    ; "git commit -m \"don't\"; A='b '--password rm -r x"
    ; "<<- --password rm -r x"
    ; "A=b\r--password rm -r x"
    ; "A=\\\n--password rm -r x"
    ; "eval A=\"--password rm -r x\""
    ; "> --password rm -r x"
    ; "x --password \"abc$(rm -r x)\" y"
    ; "TOKEN=\\rm; $TOKEN -r x"
    ; "TOKEN=rm$IFS-r; $TOKEN x"
    ; "x --password $'a\\'; rm -r x; echo '"
    ; "sh -c 'echo \"x --password \"; rm -r x; echo \"y\"'"
    ; "ssh host deploy --password 'a; rm -r x'"
    ; "sed 's/token=x/echo${IFS}y/e' f"
    ; "TOKEN=/tmp/payload.sh; sh $TOKEN"
    ; "python3 -c \"secret=os.system('id')\""
    ; "git -c alias.token=payload token"
    ]

let mask_known known text =
  let len = String.length known in
  let rec first i =
    if i + len > String.length text then None
    else if String.equal (String.sub text i len) known then Some i
    else first (i + 1)
  in
  match first 0 with
  | None -> text
  | Some i ->
    String.sub text 0 i ^ "[REDACTED]" ^ String.sub text (i + len) (String.length text - i - len)
;;

let test_a_known_value_is_masked_whole () =
  let shows what known command expected =
    check string what expected
      (shown ~redact_text:(mask_known known) (`Assoc [ "command", `String command ]))
  in
  (* The command quotes it for JSON, and the arguments quote it again: only the
     string as the call holds it still spells it once. *)
  let quoted = {|p\"w\\d-value|} in
  shows "quoted twice" quoted ({|curl -d {"t":"|} ^ quoted ^ {|"}|})
    {|{"command":"curl -d {\"t\":\"[REDACTED]\"}"}|};
  let url = "https://db.example/x?password=ab;cd" in
  shows "with a part that looks like a password" url ("deploy --url " ^ url ^ " now")
    {|{"command":"deploy --url [REDACTED] now"}|}
;;

let test_no_direct_call_became_asked () =
  let asked_now =
    List.concat_map Descriptor.public_names_of_descriptor Descriptor.public_descriptors
    |> List.filter (fun tool_name -> asks ~tool_name ~input:no_input)
  in
  check (slist string String.compare) "the asked set is unchanged"
    [] asked_now
;;

let test_shared_publication () =
  let tool_name = "keeper_artifact_transfer" in
  let request action fields = asks ~tool_name ~input:(`Assoc (("action", `String action) :: fields)) in
  let storage = "storage", `String "team" and path = "path", `String "take.wav" in
  check bool "publishing outside MASC asks" true (request "to_storage" [storage; path]);
  check bool "private exchange stays private" false (request "to_host" [path]);
  check bool "receiving delegates to the sandbox" false (request "from_storage" [storage; path]);
  check bool "listing does not publish" false (request "storage_files" [storage]);
  check bool "transfer without an identified action is not authorized" true (request "unknown" [])
;;

let test_an_in_process_write_runs () =
  List.iter
    (fun tool_name ->
       match
         Policy.verdict_for ~identity_tool_index:Masc.Keeper_identity_tool_index.empty
           ~tool_name
           ~input:no_input
       with
       | Policy.Run -> ()
       | Policy.Ask { because } ->
         failf "%s must run without asking, got Ask: %s" tool_name because)
    [ "keeper_memory_retract"; "keeper_memory_write" ]
;;

let test_internal_filesystem_name_delegates () =
  match Policy.verdict_for ~identity_tool_index:Masc.Keeper_identity_tool_index.empty
          ~tool_name:"tool_edit_file"
          ~input:(`Assoc [ "file_path", `String "lib/a.ml" ])
  with
  | Policy.Run -> ()
  | Policy.Ask { because } ->
    failf "tool_edit_file must reach its producer, got Ask: %s" because
;;

let () =
  run "keeper_tool_approval_policy"
    [ ( "the split"
      , [ test_case "over the real catalogue" `Quick
            test_the_split_over_the_real_catalogue
        ; test_case "reading is never asked about" `Quick
            test_reading_is_never_asked_about
        ; test_case "filesystem writes and Execute delegate" `Quick
            test_writes_and_execute_delegate
        ; test_case "Execute delegates whatever its input" `Quick
            test_execute_delegates_whatever_its_input
        ] )
    ; ( "unknowns"
      , [ test_case "an unclassifiable tool is asked about" `Quick
            test_an_unclassifiable_tool_is_asked_about
        ] )
    ; ( "in-process writes"
      , [ test_case "a write inside masc runs" `Quick
            test_an_in_process_write_runs
        ; test_case "publishing to shared storage asks" `Quick test_shared_publication
        ; test_case "internal filesystem alias delegates" `Quick
            test_internal_filesystem_name_delegates
        ; test_case "no direct call became asked" `Quick
            test_no_direct_call_became_asked
        ] )
    ; ( "the question"
      , [ test_case "names the call" `Quick test_the_question_names_the_call
        ; test_case "a shortened question keeps no secret" `Quick
            test_a_shortened_question_keeps_no_secret
        ; test_case "a command shows no secret value" `Quick
            test_a_command_shows_no_secret_value
        ; test_case "a command shows what is no secret" `Quick
            test_a_command_shows_what_is_no_secret
        ; test_case "a mask hides no code" `Quick test_a_mask_hides_no_code
        ; test_case "a known value is masked whole" `Quick test_a_known_value_is_masked_whole
        ] )
    ]
