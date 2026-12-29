(** What a service declaration says of the service's tools: the [works_on]
    tables, which name what a call worked on from the call's own arguments, and
    the [read_tools] list. *)

module Subject = Keeper_call_subject

let shipped id =
  match
    List.find_map
      (function
        | Keeper_oauth_declarations.Declared provider
          when String.equal provider.Keeper_oauth_provider.id id ->
            Some provider.Keeper_oauth_provider.works_on
        | Keeper_oauth_declarations.Declared _
        | Keeper_oauth_declarations.Unreadable _ -> None)
      (Keeper_oauth_declarations.all ())
  with
  | Some works_on -> works_on
  | None -> Alcotest.failf "config/identity/%s.toml does not read" id

let shown (subject : Subject.t) =
  Printf.sprintf "%s | %s | %s%s" subject.Subject.label subject.Subject.id
    (Option.value subject.Subject.url ~default:"no address")
    (if subject.Subject.opaque then " | opaque" else "")

let names what declared arguments expected =
  Alcotest.(check (list string)) what expected
    (List.map shown (Subject.of_arguments declared (`Assoc arguments)))

let repository = [ "owner", `String "acme"; "repo", `String "store" ]

let test_shipped_services_name_what_a_call_worked_on () =
  let github = shipped "github" in
  names "a pull request" github
    (("pullNumber", `Int 12) :: repository)
    [ "PR·이슈 | acme/store#12 | https://github.com/acme/store/pull/12" ];
  names "an issue shares the pull request's name" github
    (("issue_number", `Int 12) :: repository)
    [ "PR·이슈 | acme/store#12 | https://github.com/acme/store/issues/12" ];
  names "a search names nothing" github [ "query", `String "is:open" ] [];
  names "a ticket" (shipped "atlassian") [ "issueIdOrKey", `String "ACME-7" ]
    [ "티켓 | ACME-7 | no address" ];
  names "a page, by either name" (shipped "atlassian") [ "pageId", `String "900" ]
    [ "문서 | 900 | no address | opaque" ];
  names "a call can name two things" (shipped "atlassian")
    [ "pageId", `String "900"; "issueIdOrKey", `String "ACME-7" ]
    [ "티켓 | ACME-7 | no address"; "문서 | 900 | no address | opaque" ];
  names "a mail conversation" (shipped "gmail") [ "threadId", `String "19af" ]
    [ "메일 대화 | 19af | no address | opaque" ];
  let slack = shipped "slack" in
  names "a Slack file without its download URL" slack
    [ "file_id", `String "F24"; "url", `String "https://example.org/private" ]
    [ "Slack 파일 | F24 | no address | opaque" ];
  names "a Slack message joins its channel and timestamp" slack
    [ "channel_id", `String "C33"; "message_ts", `String "1745321012.000012" ]
    [ "Slack 메시지 | C33/1745321012.000012 | no address | opaque" ];
  names "no subject inferred from a query" slack [ "query", `String "in:general" ] []

let test_an_argument_that_is_no_name_names_nothing () =
  let github = shipped "github" in
  List.iter
    (fun (what, value) -> names what github (("pullNumber", value) :: repository) [])
    [ "null", `Null
    ; "a blank text", `String " "
    ; "text with a line break", `String "12\n13"
    ; "a fraction", `Float 1.5
    ; "a list", `List [ `Int 12 ]
    ];
  names "one name is missing" github [ "owner", `String "acme"; "pullNumber", `Int 12 ] [];
  Alcotest.(check (list string)) "arguments that are not an object" []
    (List.map shown (Subject.of_arguments github (`String "acme/store#12")))

let test_a_value_stays_inside_its_place_in_the_address () =
  names "every reserved character is encoded" (shipped "github")
    [ "owner", `String "acme"; "repo", `String "a/b?c#d"; "pullNumber", `Int 1 ]
    [ "PR·이슈 | acme/a/b?c#d#1 | https://github.com/acme/a%2Fb%3Fc%23d/pull/1" ]

let load table =
  Keeper_oauth_provider.load ~file_name:"acme"
    ~contents:
      (String.concat "\n"
         ([ {|id = "acme"|}
          ; {|label = "Acme"|}
          ; {|mcp_url = "https://mcp.acme.test/mcp"|}
          ; {|access_token_env = "ACME_ACCESS_TOKEN"|}
          ; {|expires_at_env = "ACME_ACCESS_TOKEN_EXPIRES_AT"|}
          ; {|refresh_token_file = "/home/keeper/.acme/refresh_token"|}
          ; {|renew_before_sec = 600|}
          ]
          @ table))

let refusal table =
  match load table with
  | Ok _ -> "accepted"
  | Error error -> Keeper_oauth_provider.error_to_string error

let test_a_table_that_cannot_name_a_thing_is_refused () =
  let table lines = "[[works_on]]" :: {|label = "Item"|} :: lines in
  let braces = "text whose {names} are closed, not empty and hold no brace" in
  let host = "an https:// address whose host is written out, with a / after it" in
  List.iter
    (fun (expected, lines) -> Alcotest.(check string) expected expected (refusal lines))
    [ "accepted", []
    ; "accepted", table [ {|id = "{item}"|}; {|url = "https://acme.test/{item}"|} ]
    ; "works_on must be an array of tables", [ {|works_on = "item"|} ]
    ; "works_on[0].id is required", table []
    ; "works_on[0].id must be text with at least one {name} of an argument"
      , table [ {|id = "item"|} ]
    ; "works_on[0].id must be " ^ braces, table [ {|id = "{item"|} ]
    ; "works_on[0].id must be " ^ braces, table [ {|id = "item}"|} ]
    ; "works_on[0].id must be " ^ braces, table [ {|id = "{}"|} ]
    ; "works_on[0].id must be " ^ braces, table [ {|id = "{a{b}}"|} ]
    ; "works_on[0].url must be " ^ host
      , table [ {|id = "{item}"|}; {|url = "http://acme.test/{item}"|} ]
    ; "works_on[0].url must be " ^ host
      , table [ {|id = "{item}"|}; {|url = "https://{item}/x"|} ]
    ; "works_on[0].url must be " ^ host
      , table [ {|id = "{item}"|}; {|url = "https://acme.test{item}/x"|} ]
    ; "works_on[0].url must be an address that holds only {names} the id holds"
      , table [ {|id = "{item}"|}; {|url = "https://acme.test/{other}"|} ]
    ; "works_on[0].title is not a field of this file"
      , table [ {|id = "{item}"|}; {|title = "Item"|} ]
    ]

let test_the_reads_a_service_declares () =
  let reads lines =
    match load lines with
    | Ok provider -> String.concat " " provider.Keeper_oauth_provider.read_tools
    | Error error -> Keeper_oauth_provider.error_to_string error
  in
  List.iter
    (fun (expected, lines) -> Alcotest.(check string) expected expected (reads lines))
    [ "", []
    ; "getItem search", [ {|read_tools = ["getItem", "search"]|} ]
    ; "read_tools must be an array of strings", [ {|read_tools = "getItem"|} ]
    ; "read_tools must be an array of strings", [ {|read_tools = [1]|} ]
    ]

let test_atlassian_declares_reads_and_no_writes () =
  let declared =
    List.find_map
      (function
        | Keeper_oauth_declarations.Declared provider
          when String.equal provider.Keeper_oauth_provider.id "atlassian" ->
            Some provider.Keeper_oauth_provider.read_tools
        | Keeper_oauth_declarations.Declared _
        | Keeper_oauth_declarations.Unreadable _ -> None)
      (Keeper_oauth_declarations.all ())
  in
  let reads = Option.value declared ~default:[] in
  let has name = List.mem name reads in
  Alcotest.(check bool) "a search is a read" true (has "searchJiraIssuesUsingJql");
  List.iter
    (fun name -> Alcotest.(check bool) name false (has name))
    [ "createJiraIssue"; "editJiraIssue"; "addOrEditJiraIssueComment"; "executeRead"
    ; "executeWrite"; "executeDestructive"
    ]

let () =
  Alcotest.run "keeper_call_subject"
    [ ( "works_on"
      , [ Alcotest.test_case "the shipped services name what a call worked on" `Quick
            test_shipped_services_name_what_a_call_worked_on
        ; Alcotest.test_case "an argument that is no name names nothing" `Quick
            test_an_argument_that_is_no_name_names_nothing
        ; Alcotest.test_case "a value stays inside its place in the address" `Quick
            test_a_value_stays_inside_its_place_in_the_address
        ; Alcotest.test_case "a table that cannot name a thing is refused" `Quick
            test_a_table_that_cannot_name_a_thing_is_refused
        ] )
    ; ( "read_tools"
      , [ Alcotest.test_case "a declaration lists the reads of its service" `Quick
            test_the_reads_a_service_declares
        ; Alcotest.test_case "the shipped Atlassian file lists no write" `Quick
            test_atlassian_declares_reads_and_no_writes
        ] )
    ]
