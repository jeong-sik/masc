(** The server reads the open pull requests of each
    registered GitHub repository with the declared reader Keeper's token.

    Every case answers from a stub transport, so what is under test is what
    the server makes of GitHub's answer and of its own declarations, not the
    network. *)

module Pulls = Server_repository_pulls
module Facts = Masc.Repository_pulls

let failf = Alcotest.failf

let now () = 1_790_000_000.

let temp_base_path () =
  let path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-repository-pulls-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir path 0o700;
  path

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o700)

let write_file path text =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc text)

let ok_response body =
  Ok { Pulls.status = 200; body; rate_limit_remaining = Some 4990; rate_limit_reset = None; retry_after_s = None }

let pull_node
      ?(author = {|{"name":"edgar"}|})
      ?(mergeable = {|"mergeable":"MERGEABLE",|})
      ~number
      ~draft
      ~review
      ~rollup
      ()
  =
  Printf.sprintf
    {|{"number":%d,"isDraft":%b,
       "reviewDecision":%s,%s
       "authored":{"nodes":[{"commit":{"parents":{"totalCount":1},"author":%s}}]},
       "head":{"nodes":[{"commit":{"statusCheckRollup":%s}}]}}|}
    number
    draft
    review
    mergeable
    author
    rollup

(* A [statusCheckRollup] as the reader's query asks for it: how many check
   runs and how many commit statuses the head commit has in each state. *)
let rollup_json ?(statuses = []) runs =
  let entries counts =
    counts
    |> List.map (fun (state, count) -> Printf.sprintf {|{"state":%S,"count":%d}|} state count)
    |> String.concat ","
  in
  Printf.sprintf
    {|{"contexts":{"checkRunCountsByState":[%s],"statusContextCountsByState":[%s]}}|}
    (entries runs)
    (entries statuses)

let page ~has_next ~cursor nodes =
  Printf.sprintf
    {|{"data":{"repository":{"pullRequests":{"pageInfo":{"hasNextPage":%b,"endCursor":%s},"nodes":[%s]}}}}|}
    has_next
    (match cursor with Some c -> Printf.sprintf "%S" c | None -> "null")
    (String.concat "," nodes)

(* The [after] variable each request carried, in order. *)
let recording_stub answers =
  let requests = ref [] in
  let remaining = ref answers in
  let http_post ~url:_ ~token ~body =
    let after =
      match body with
      | `Assoc fields ->
        (match List.assoc_opt "variables" fields with
         | Some (`Assoc vars) -> List.assoc_opt "after" vars
         | _ -> None)
      | _ -> None
    in
    requests := (token, after) :: !requests;
    match !remaining with
    | answer :: rest ->
      remaining := rest;
      answer
    | [] -> failf "the reader asked GitHub more times than the case answers"
  in
  http_post, fun () -> List.rev !requests

let never_called ~url:_ ~token:_ ~body:_ =
  failf "the reader must not reach GitHub in this case"

let read_or_fail = function
  | Facts.Pulls_read { pulls; undecodable; _ } -> pulls, undecodable
  | Facts.Pulls_failed _ -> failf "expected Pulls_read, got Pulls_failed"
  | Facts.Pulls_not_read -> failf "expected Pulls_read, got Pulls_not_read"
  | Facts.Pulls_not_github -> failf "expected Pulls_read, got Pulls_not_github"

let test_decodes_two_pages () =
  let first =
    page
      ~has_next:true
      ~cursor:(Some "Y3Vyc29yOjE=")
      [ pull_node ~number:38091 ~draft:true ~review:"null" ~rollup:"null" ()
      ; pull_node
          ~number:38054
          ~draft:false
          ~review:{|"APPROVED"|}
          ~rollup:(rollup_json [ "SUCCESS", 1 ]) ()
      ]
  in
  let second =
    page
      ~has_next:false
      ~cursor:None
      [ pull_node
          ~number:38030
          ~draft:false
          ~review:{|"REVIEW_REQUIRED"|}
          ~rollup:(rollup_json [ "IN_PROGRESS", 1 ]) ()
      ]
  in
  let http_post, requests = recording_stub [ ok_response first; ok_response second ] in
  let pulls, undecodable =
    Pulls.read_repository ~now ~http_post ~token:"gho_reader" "jeong-sik/masc" |> read_or_fail
  in
  Alcotest.(check int) "no row is undecodable" 0 undecodable;
  Alcotest.(check (list int)) "every page is read, in order" [ 38091; 38054; 38030 ]
    (List.map (fun (p : Facts.pull_request) -> p.number) pulls);
  (match pulls with
   | [ draft; approved; waiting ] ->
     Alcotest.(check bool) "draft" true draft.draft;
     Alcotest.(check bool) "no rollup reads as no checks" true (draft.checks = Facts.Checks_none);
     Alcotest.(check bool) "no decision reads as no review" true (draft.review = Facts.Review_none);
     Alcotest.(check bool) "a passed run" true (approved.checks = Facts.Checks_passing);
     Alcotest.(check bool) "APPROVED" true (approved.review = Facts.Review_approved);
     Alcotest.(check bool) "a run in progress" true (waiting.checks = Facts.Checks_running);
     Alcotest.(check bool) "REVIEW_REQUIRED" true (waiting.review = Facts.Review_waiting);
     Alcotest.(check string) "slug" "jeong-sik/masc" waiting.repo_slug
   | _ -> failf "expected three pull requests");
  match requests () with
  | [ ("gho_reader", Some `Null); ("gho_reader", Some (`String "Y3Vyc29yOjE=")) ] -> ()
  | _ -> failf "the second page must be asked for with the first page's cursor and the same token"

let test_unknown_enum_is_counted () =
  let body =
    page
      ~has_next:false
      ~cursor:None
      [ pull_node ~number:1 ~draft:false ~review:"null" ~rollup:(rollup_json [ "SUCCESS", 1 ]) ()
      ; pull_node
          ~number:2
          ~draft:false
          ~review:"null"
          ~rollup:(rollup_json [ "QUEUED_FOR_SOMETHING_NEW", 1 ]) ()
      ; pull_node ~number:3 ~draft:false ~review:{|"DISMISSED_NEW"|} ~rollup:"null" ()
      ; {|{"number":4,"isDraft":false,
          "reviewDecision":null,"mergeable":"MERGEABLE",
          "authored":{"nodes":[{"commit":{"parents":{"totalCount":1},"author":null}}]},
          "head":{"nodes":[{"commit":{}}]}}|}
      ]
  in
  let http_post, _ = recording_stub [ ok_response body ] in
  let pulls, undecodable =
    Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> read_or_fail
  in
  Alcotest.(check int) "unknown members and a missing rollup key are counted" 3 undecodable;
  Alcotest.(check (list int)) "they are not shown as some known state" [ 1 ]
    (List.map (fun (p : Facts.pull_request) -> p.number) pulls)

(* GitHub's rollup state reads FAILURE for a cancelled run, and a run that a
   newer run of its concurrency group stopped is cancelled, not failed. So the
   reader counts the runs by state itself, and a cancelled run decides
   nothing. *)
let checks_of_rollup rollup =
  let body =
    page ~has_next:false ~cursor:None [ pull_node ~number:1 ~draft:false ~review:"null" ~rollup () ]
  in
  let http_post, _ = recording_stub [ ok_response body ] in
  match Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> read_or_fail with
  | [ pull ], 0 -> Facts.check_state_to_string pull.checks
  | _ -> failf "the row must decode"

let test_a_cancelled_run_is_no_verdict () =
  List.iter
    (fun (name, rollup, expected) ->
      Alcotest.(check string) name expected (checks_of_rollup rollup))
    [ "only cancelled runs", rollup_json [ "CANCELLED", 2 ], "none"
    ; "a cancelled run beside passed ones", rollup_json [ "CANCELLED", 1; "SUCCESS", 3 ], "passing"
    ; "skipped and neutral runs pass", rollup_json [ "SKIPPED", 2; "NEUTRAL", 1 ], "passing"
    ; ( "a failed run decides, cancelled runs or not"
      , rollup_json [ "CANCELLED", 1; "FAILURE", 1; "SUCCESS", 2 ]
      , "failing" )
    ; "a timed out run fails", rollup_json [ "TIMED_OUT", 1; "SUCCESS", 1 ], "failing"
    ; "a run that did not start fails", rollup_json [ "STARTUP_FAILURE", 1 ], "failing"
    ; "a run that needs a person fails", rollup_json [ "ACTION_REQUIRED", 1 ], "failing"
    ; "a stale run fails", rollup_json [ "STALE", 1 ], "failing"
    ; ( "an unfinished run keeps the head running"
      , rollup_json [ "CANCELLED", 1; "QUEUED", 1; "SUCCESS", 1 ]
      , "running" )
    ; "a run in progress", rollup_json [ "IN_PROGRESS", 1 ], "running"
    ; "a pending run", rollup_json [ "PENDING", 1 ], "running"
    ; "a waiting run", rollup_json [ "WAITING", 1 ], "running"
    ; ( "a failed run outranks an unfinished one"
      , rollup_json [ "FAILURE", 1; "IN_PROGRESS", 1 ]
      , "failing" )
    ; "a failed status", rollup_json ~statuses:[ "FAILURE", 1 ] [ "SUCCESS", 1 ], "failing"
    ; "an errored status", rollup_json ~statuses:[ "ERROR", 1 ] [], "failing"
    ; "a pending status", rollup_json ~statuses:[ "PENDING", 1 ] [ "SUCCESS", 1 ], "running"
    ; "an expected status", rollup_json ~statuses:[ "EXPECTED", 1 ] [], "running"
    ; ( "a passed status beside a cancelled run"
      , rollup_json ~statuses:[ "SUCCESS", 1 ] [ "CANCELLED", 1 ]
      , "passing" )
    ; "no state has a count", rollup_json [], "none"
    ; ( "states GitHub lists with a count of 0 are not read"
      , rollup_json [ "CANCELLED", 0; "FAILURE", 0; "SOMETHING_NEW", 0; "SUCCESS", 4 ]
      , "passing" )
    ]

let test_unreadable_check_counts_are_counted () =
  let body =
    page
      ~has_next:false
      ~cursor:None
      [ pull_node ~number:1 ~draft:false ~review:"null" ~rollup:(rollup_json [ "SUCCESS", 1 ]) ()
      ; pull_node ~number:2 ~draft:false ~review:"null" ~rollup:(rollup_json [ "SUCCESS", -1 ]) ()
      ; pull_node
          ~number:3
          ~draft:false
          ~review:"null"
          ~rollup:
            {|{"contexts":{"checkRunCountsByState":[{"state":"SUCCESS","count":"3"}],"statusContextCountsByState":[]}}|}
          ()
      ; pull_node
          ~number:4
          ~draft:false
          ~review:"null"
          ~rollup:{|{"contexts":{"checkRunCountsByState":[{"state":"SUCCESS","count":1}]}}|}
          ()
      ; pull_node ~number:5 ~draft:false ~review:"null" ~rollup:(rollup_json [ "COMPLETED", 1 ]) ()
      ; pull_node ~number:6 ~draft:false ~review:"null" ~rollup:{|{"state":"SUCCESS"}|} ()
      ; pull_node
          ~number:7
          ~draft:false
          ~review:"null"
          ~rollup:(rollup_json ~statuses:[ "SOMETHING_NEW", 1 ] [])
          ()
      ; pull_node ~number:8 ~draft:false ~review:"null" ~rollup:{|{"contexts":null}|} ()
      ]
  in
  let http_post, _ = recording_stub [ ok_response body ] in
  let pulls, undecodable =
    Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> read_or_fail
  in
  Alcotest.(check int)
    "a negative count, a count that is no number, a missing list, a check run state and a status state not read, null contexts and a rollup without counts"
    7
    undecodable;
  Alcotest.(check (list int)) "only the readable row is shown" [ 1 ]
    (List.map (fun (p : Facts.pull_request) -> p.number) pulls)

let failure_or_fail = function
  | Facts.Pulls_failed { failure; _ } -> failure
  | Facts.Pulls_read _ -> failf "expected Pulls_failed, got Pulls_read"
  | Facts.Pulls_not_read -> failf "expected Pulls_failed, got Pulls_not_read"
  | Facts.Pulls_not_github -> failf "expected Pulls_failed, got Pulls_not_github"

let test_not_visible_is_a_failure_not_an_empty_list () =
  let graphql_not_found =
    ok_response
      {|{"data":{"repository":null},"errors":[{"type":"NOT_FOUND","path":["repository"],
         "message":"Could not resolve to a Repository with the name 'o/wkbl'."}]}|}
  in
  List.iter
    (fun answer ->
      let http_post, _ = recording_stub [ answer ] in
      match Pulls.read_repository ~now ~http_post ~token:"t" "o/wkbl" |> failure_or_fail with
      | Facts.Repository_not_visible -> ()
      | _ -> failf "a repository the reader cannot see must read as not visible")
    [ graphql_not_found ]

let test_rate_limit_carries_reset () =
  let limited =
    Ok
      { Pulls.status = 403
      ; body = {|{"message":"API rate limit exceeded"}|}
      ; rate_limit_remaining = Some 0
      ; rate_limit_reset = Some 1_790_003_600.
      ; retry_after_s = None
      }
  in
  let http_post, _ = recording_stub [ limited ] in
  match Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> failure_or_fail with
  | Facts.Rate_limited { reset_at = Some at } ->
    Alcotest.(check (float 0.)) "GitHub's reset time" 1_790_003_600. at
  | _ -> failf "an exhausted limit must read as rate limited with its reset time"

let repository ~id ~url =
  { Repo_manager_types.id
  ; name = id
  ; url
  ; local_path = "repos/" ^ id
  ; aliases = []
  ; default_branch = "main"
  ; keepers = []
  ; status = Repo_manager_types.Active
  ; auto_sync = false
  ; sync_interval = 0
  ; created_at = Int64.zero
  ; updated_at = Int64.zero
  }

let register base_path =
  match
    Repo_store.save_all
      ~base_path
      [ repository ~id:"masc" ~url:"https://github.com/jeong-sik/masc.git"
      ; repository ~id:"mirror" ~url:"https://gitlab.example/o/r.git"
      ]
  with
  | Ok () -> ()
  | Error message -> failf "save_all: %s" message

let pulls_by_id snapshot =
  List.map
    (fun (entry : Facts.repository_entry) -> entry.repository_id, entry.pulls)
    snapshot.Facts.repositories

let test_reader_not_declared_reads_nothing () =
  let base_path = temp_base_path () in
  register base_path;
  let snapshot =
    Pulls.refresh ~now ~http_post:never_called ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial
  in
  (match snapshot.reader with
   | Facts.Reader_not_declared -> ()
   | _ -> failf "no [repositories] github_token_file must read as not declared");
  match pulls_by_id snapshot with
  | [ ("masc", Facts.Pulls_not_read); ("mirror", Facts.Pulls_not_github) ] -> ()
  | _ -> failf "a GitHub repository stays unread and a non-GitHub one says so"

let test_unknown_key_is_refused () =
  let base_path = temp_base_path () in
  write_file
    (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
    "[repositories]\npr_raeder = \"edgar\"\n";
  let snapshot =
    Pulls.refresh ~now ~http_post:never_called ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial
  in
  match snapshot.reader with
  | Facts.Reader_declaration_invalid _ -> ()
  | _ -> failf "a misspelt key must not read as no declaration"

(* A workspace whose reader is ready: runtime.toml names the token file in
   the workspace, and the file holds [token] with no permission for group or
   others. One GitHub repository is registered. *)
let token_file_of base_path = Filename.concat base_path "github-reader-token"

let write_reader_token base_path token =
  let path = token_file_of base_path in
  write_file path token;
  Unix.chmod path 0o600

(* [\[repositories\]] naming the workspace's token file, then [rest]. *)
let declare_reader ?(rest = "") base_path =
  write_file
    (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
    (Printf.sprintf "[repositories]\ngithub_token_file = %S\n%s" (token_file_of base_path) rest)

let ready_base_path ~token =
  let base_path = temp_base_path () in
  (match
     Repo_store.save_all
       ~base_path
       [ repository ~id:"masc" ~url:"https://github.com/jeong-sik/masc.git" ]
   with
   | Ok () -> ()
   | Error message -> failf "save_all: %s" message);
  declare_reader base_path;
  write_reader_token base_path token;
  base_path

(* Each check of the credential file is named, and GitHub is not asked with
   anything else. *)
let test_a_token_file_that_fails_its_check_is_named () =
  let unreadable ~why ~expected prepare =
    let base_path = temp_base_path () in
    register base_path;
    prepare base_path;
    let snapshot =
      Pulls.refresh ~now ~http_post:never_called ~config:(Masc.Workspace.default_config base_path)
        ~previous:Facts.initial
    in
    match snapshot.reader with
    | Facts.Reader_token_unreadable error when error = expected -> ()
    | reader ->
      failf "%s: got %s" why (Yojson.Safe.to_string (Facts.reader_to_yojson reader))
  in
  unreadable ~why:"no file at the path" ~expected:Runtime_api_key_file.Missing declare_reader;
  unreadable ~why:"a file others can read" ~expected:Runtime_api_key_file.Not_private (fun base_path ->
    declare_reader base_path;
    write_reader_token base_path "gho_reader";
    Unix.chmod (token_file_of base_path) 0o644);
  unreadable ~why:"an empty file" ~expected:Runtime_api_key_file.Empty (fun base_path ->
    declare_reader base_path;
    write_reader_token base_path "\n");
  unreadable ~why:"a relative path" ~expected:Runtime_api_key_file.Relative_path (fun base_path ->
    write_file
      (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
      "[repositories]\ngithub_token_file = \"github-reader-token\"\n");
  Alcotest.(check string) "the JSON names the check, not the path"
    {|{"state":"token_unreadable","error":"not_private"}|}
    (Yojson.Safe.to_string
       (Facts.reader_to_yojson (Facts.Reader_token_unreadable Runtime_api_key_file.Not_private)))

(* The Keeper reader is gone (hard cut). A runtime.toml that still names one
   is refused by the key's name, even beside a token file, so the operator
   sees what to delete instead of a reader that quietly changed account. *)
let test_the_removed_pr_reader_key_is_refused_by_name () =
  let base_path = ready_base_path ~token:"gho_reader" in
  declare_reader ~rest:"pr_reader = \"edgar\"\n" base_path;
  let snapshot =
    Pulls.refresh ~now ~http_post:never_called ~config:(Masc.Workspace.default_config base_path)
      ~previous:Facts.initial
  in
  match snapshot.reader with
  | Facts.Reader_declaration_invalid reason ->
    Alcotest.(check string) "the refusal names pr_reader"
      {|[repositories] has unknown key "pr_reader"|} reason
  | _ -> failf "a leftover pr_reader must refuse the declaration"

(* Answers every call with [answer] and counts the calls. *)
let counting_stub answer =
  let calls = ref 0 in
  let tokens = ref [] in
  let http_post ~url:_ ~token ~body:_ =
    incr calls;
    tokens := token :: !tokens;
    answer
  in
  http_post, calls, tokens

let masc_pulls snapshot =
  match pulls_by_id snapshot with
  | [ ("masc", pulls) ] -> pulls
  | _ -> failf "expected the one registered repository"

(* A workspace whose [repositories] table names a GitHub Enterprise endpoint:
   the token file then holds a token of that host. *)
let enterprise_host = "ghe.example"
let enterprise_graphql_url = "https://ghe.example/api/graphql"

let enterprise_base_path ~token =
  let base_path = temp_base_path () in
  (match
     Repo_store.save_all
       ~base_path
       [ repository ~id:"ghe" ~url:"https://ghe.example/o/r.git"
       ; repository ~id:"masc" ~url:"https://github.com/jeong-sik/masc.git"
       ]
   with
   | Ok () -> ()
   | Error message -> failf "save_all: %s" message);
  declare_reader
    ~rest:(Printf.sprintf "github_host = %S\ngraphql_url = %S\n" enterprise_host enterprise_graphql_url)
    base_path;
  write_reader_token base_path token;
  base_path

(* Answers every call with [answer] and records the URL each call was posted to. *)
let url_recording_stub answer =
  let urls = ref [] in
  let http_post ~url ~token:_ ~body:_ =
    urls := url :: !urls;
    answer
  in
  http_post, urls

let test_configured_endpoint_reads_its_own_host () =
  let base_path = enterprise_base_path ~token:"ghe_reader_token" in
  let http_post, urls =
    url_recording_stub (ok_response (page ~has_next:false ~cursor:None []))
  in
  let snapshot =
    Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial
  in
  (match snapshot.reader with
   | Facts.Reader_ready -> ()
   | _ -> failf "a declared token file with the host's endpoint must be ready");
  Alcotest.(check (list string))
    "every page goes to the configured endpoint"
    [ enterprise_graphql_url ]
    !urls;
  match pulls_by_id snapshot with
  | [ ("ghe", Facts.Pulls_read { pulls = []; _ }); ("masc", Facts.Pulls_not_github) ] -> ()
  | _ -> failf "the enterprise remote is read and the github.com one is not this endpoint's"

(* DNS names are case-insensitive (RFC 4343): a host declared in other case
   than the remote is still the same host. The [owner/repo] path keeps the
   remote's case. *)
let test_host_case_does_not_hide_the_remote () =
  let base_path = enterprise_base_path ~token:"ghe_reader_token" in
  (match
     Repo_store.save_all
       ~base_path
       [ repository ~id:"ghe" ~url:"https://Ghe.Example/Owner/Repo.git" ]
   with
   | Ok () -> ()
   | Error message -> failf "save_all: %s" message);
  declare_reader
    ~rest:(Printf.sprintf "github_host = \"GHE.EXAMPLE\"\ngraphql_url = %S\n" enterprise_graphql_url)
    base_path;
  let http_post, urls =
    url_recording_stub (ok_response (page ~has_next:false ~cursor:None []))
  in
  let snapshot =
    Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial
  in
  (match snapshot.reader with
   | Facts.Reader_ready -> ()
   | _ -> failf "an upper-case host must still resolve");
  Alcotest.(check (list string)) "the remote is read" [ enterprise_graphql_url ] !urls;
  match snapshot.repositories with
  | [ { Facts.repository_id = "ghe"; slug; pulls = Facts.Pulls_read _; _ } ] ->
    Alcotest.(check (option string)) "the path keeps its case" (Some "Owner/Repo") slug
  | _ -> failf "a remote whose host differs only in case must be read"

let test_absent_endpoint_keys_keep_the_github_defaults () =
  Alcotest.(check string) "default host" "github.com" Pulls.default_github_host;
  Alcotest.(check string)
    "default endpoint"
    "https://api.github.com/graphql"
    Pulls.default_graphql_url;
  let base_path = ready_base_path ~token:"[REDACTED]" in
  let http_post, urls =
    url_recording_stub (ok_response (page ~has_next:false ~cursor:None []))
  in
  let snapshot =
    Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial
  in
  Alcotest.(check (list string))
    "an undeclared endpoint posts to the default"
    [ Pulls.default_graphql_url ]
    !urls;
  match masc_pulls snapshot with
  | Facts.Pulls_read _ -> ()
  | _ -> failf "the default endpoint reads the github.com remote"

let test_explicit_default_host_needs_no_endpoint () =
  let base_path = ready_base_path ~token:"[REDACTED]" in
  declare_reader ~rest:"github_host = \"github.com\"\n" base_path;
  let http_post, urls =
    url_recording_stub (ok_response (page ~has_next:false ~cursor:None []))
  in
  let snapshot =
    Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial
  in
  (match snapshot.reader with
   | Facts.Reader_ready -> ()
   | _ -> failf "naming the default host explicitly must still resolve");
  Alcotest.(check (list string))
    "the default host posts to the default endpoint"
    [ Pulls.default_graphql_url ]
    !urls

let test_lone_endpoint_is_a_proxy_for_the_default_host () =
  let proxy_url = "https://proxy.example/github-graphql" in
  let base_path = ready_base_path ~token:"[REDACTED]" in
  declare_reader ~rest:(Printf.sprintf "graphql_url = %S\n" proxy_url) base_path;
  let http_post, urls =
    url_recording_stub (ok_response (page ~has_next:false ~cursor:None []))
  in
  let snapshot =
    Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial
  in
  (match snapshot.reader with
   | Facts.Reader_ready -> ()
   | _ -> failf "a lone endpoint must resolve as a proxy for the default host");
  Alcotest.(check (list string)) "pages go to the lone endpoint" [ proxy_url ] !urls;
  match masc_pulls snapshot with
  | Facts.Pulls_read _ -> ()
  | _ -> failf "the proxied read still parses the github.com remote"

let test_bad_endpoint_keys_are_invalid () =
  let cases =
    [ "github_host = \"https://ghe.example\"", "a scheme is not a bare hostname"
    ; "github_host = \"ghe.example/o\"", "a path is not a bare hostname"
    ; "github_host = \"ghe.example:8080\"", "a port is not a bare hostname"
    ; "github_host = \"\"", "an empty host names nothing"
    ; "github_host = 42", "a non-string host is not a hostname"
    ; "github_host = \"ghe.example\"", "a non-default host without its endpoint has no valid reading"
    ; "graphql_url = \"http://ghe.example/api/graphql\"", "a plaintext endpoint would publish the token"
    ; "graphql_url = \"ghe.example/api/graphql\"", "a schemeless endpoint is not a URL"
    ; "graphql_url = \"https://\"", "a bare scheme names no endpoint"
    ; "graphql_url = 42", "a non-string endpoint is not a URL"
    ]
  in
  List.iter
    (fun (declaration, why) ->
      let base_path = temp_base_path () in
      write_file
        (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
        (Printf.sprintf "[repositories]\ngithub_token_file = \"/nonexistent/token\"\n%s\n" declaration);
      let snapshot =
        Pulls.refresh
          ~now
          ~http_post:never_called
          ~config:(Masc.Workspace.default_config base_path)
          ~previous:Facts.initial
      in
      match snapshot.reader with
      | Facts.Reader_declaration_invalid _ -> ()
      | _ -> failf "%s: %s" declaration why)
    cases

let test_reader_ready_reads_with_the_token_file () =
  let base_path = ready_base_path ~token:"gho_from_file" in
  let http_post, calls, tokens =
    counting_stub (ok_response (page ~has_next:false ~cursor:None []))
  in
  let snapshot = Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial in
  (match snapshot.reader with
   | Facts.Reader_ready -> ()
   | _ -> failf "a declared token file that passes its check must be ready");
  Alcotest.(check int) "one call" 1 !calls;
  Alcotest.(check (list string)) "the file's token is sent" [ "gho_from_file" ] !tokens;
  match masc_pulls snapshot with
  | Facts.Pulls_read { pulls = []; undecodable = 0; _ } -> ()
  | _ -> failf "an empty page reads as no open pull requests"

(* A refresh that raises keeps the last rows but marks them; the next
   refresh that returns clears the mark from its own reading. *)
let test_a_raised_refresh_marks_the_rows_until_the_next_one_returns () =
  let base_path = ready_base_path ~token:"gho_from_file" in
  let config = Masc.Workspace.default_config base_path in
  let http_post, _, _ = counting_stub (ok_response (page ~has_next:false ~cursor:None [])) in
  let first = Pulls.refresh ~now ~http_post ~config ~previous:Facts.initial in
  Alcotest.(check bool) "a returned refresh carries no mark" true
    (Option.is_none first.repositories_error);
  let raising ~url:_ ~token:_ ~body:_ = failwith "transport broke" in
  let raised =
    match Pulls.refresh ~now ~http_post:raising ~config ~previous:first with
    | _ -> failf "a transport that raises must escape refresh for start to catch"
    | exception (Failure _ as exn) -> Pulls.refresh_raised ~previous:first exn
  in
  Alcotest.(check bool) "the raise is said" true (Option.is_some raised.repositories_error);
  Alcotest.(check int) "the last rows stay"
    (List.length first.repositories) (List.length raised.repositories);
  let next = Pulls.refresh ~now ~http_post ~config ~previous:raised in
  Alcotest.(check bool) "the next returned refresh clears the mark" true
    (Option.is_none next.repositories_error)

let test_rejected_token_is_not_sent_again () =
  let base_path = ready_base_path ~token:"gho_revoked" in
  let rejected =
    Ok { Pulls.status = 401; body = "{}"; rate_limit_remaining = None; rate_limit_reset = None; retry_after_s = None }
  in
  let http_post, calls, _ = counting_stub rejected in
  let first = Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial in
  let later () = now () +. 60. in
  let second = Pulls.refresh ~now:later ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:first in
  Alcotest.(check int) "the same refused token is sent once" 1 !calls;
  (match masc_pulls second with
   | Facts.Pulls_failed { failure = Facts.Token_rejected; observed_at } ->
     Alcotest.(check (float 0.)) "the first refusal's time stands" (now ()) observed_at
   | _ -> failf "the refusal must stay on screen while the token is unchanged");
  (match second.rejected_token with
   | Some { Facts.token_digest; graphql_url } ->
     Alcotest.(check bool) "the digest is not the token" false (String.equal token_digest "gho_revoked");
     Alcotest.(check string) "the refusing endpoint is kept" Pulls.default_graphql_url graphql_url
   | None -> failf "the refused token's digest must be kept");
  write_reader_token base_path "gho_new_login";
  let _third = Pulls.refresh ~now:later ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:second in
  Alcotest.(check int) "a new token is asked about" 2 !calls

(* A refusal is one endpoint's answer about the token. Correcting
   [graphql_url] while the token stays the same must ask the new endpoint,
   not keep showing the old endpoint's 401. *)
let test_a_new_endpoint_asks_about_a_refused_token () =
  let refusing_url = "https://wrong.example/graphql" in
  let base_path = ready_base_path ~token:"gho_reader" in
  let declare graphql_url =
    declare_reader ~rest:(Printf.sprintf "graphql_url = %S\n" graphql_url) base_path
  in
  let urls = ref [] in
  let http_post ~url ~token:_ ~body:_ =
    urls := url :: !urls;
    if String.equal url refusing_url
    then
      Ok { Pulls.status = 401; body = "{}"; rate_limit_remaining = None; rate_limit_reset = None; retry_after_s = None }
    else ok_response (page ~has_next:false ~cursor:None [])
  in
  let config = Masc.Workspace.default_config base_path in
  declare refusing_url;
  let first = Pulls.refresh ~now ~http_post ~config ~previous:Facts.initial in
  (match masc_pulls first with
   | Facts.Pulls_failed { failure = Facts.Token_rejected; _ } -> ()
   | _ -> failf "the refusing endpoint's 401 must read as a rejected token");
  declare Pulls.default_graphql_url;
  let later () = now () +. 60. in
  let second = Pulls.refresh ~now:later ~http_post ~config ~previous:first in
  Alcotest.(check (list string))
    "the corrected endpoint is asked with the same token"
    [ refusing_url; Pulls.default_graphql_url ]
    (List.rev !urls);
  (match masc_pulls second with
   | Facts.Pulls_read _ -> ()
   | _ -> failf "the corrected endpoint's answer must replace the old refusal");
  match second.rejected_token with
  | None -> ()
  | Some _ -> failf "no refusal is held once the new endpoint answers"

(* GitHub's secondary rate limit: 403 with [retry-after] while the primary
   quota still has requests left. Reading it as a plain 403 would ask again
   every 60 s during the wait GitHub asked for. *)
let test_secondary_limit_waits_for_retry_after () =
  let base_path = ready_base_path ~token:"gho_reader" in
  let retry_after_s = 120 in
  let limited =
    Ok
      { Pulls.status = 403
      ; body = {|{"message":"You have exceeded a secondary rate limit."}|}
      ; rate_limit_remaining = Some 4000
      ; rate_limit_reset = Some (now () +. 3000.)
      ; retry_after_s = Some retry_after_s
      }
  in
  let http_post, calls, _ = counting_stub limited in
  let config = Masc.Workspace.default_config base_path in
  let first = Pulls.refresh ~now ~http_post ~config ~previous:Facts.initial in
  let wait_ends = now () +. Float.of_int retry_after_s in
  (match masc_pulls first with
   | Facts.Pulls_failed { failure = Facts.Rate_limited { reset_at = Some at }; _ } ->
     Alcotest.(check (float 0.)) "retry-after is the wait, not the primary reset" wait_ends at
   | _ -> failf "403 with retry-after must read as rate limited");
  let during () = wait_ends -. 1. in
  let second = Pulls.refresh ~now:during ~http_post ~config ~previous:first in
  Alcotest.(check int) "no call during retry-after" 1 !calls;
  let after () = wait_ends in
  let _third = Pulls.refresh ~now:after ~http_post ~config ~previous:second in
  Alcotest.(check int) "asked again when retry-after ends" 2 !calls

let test_plain_403_is_forbidden () =
  let forbidden =
    Ok
      { Pulls.status = 403
      ; body = {|{"message":"Resource protected by organization SAML enforcement."}|}
      ; rate_limit_remaining = Some 4000
      ; rate_limit_reset = None
      ; retry_after_s = None
      }
  in
  let http_post, _ = recording_stub [ forbidden ] in
  match Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> failure_or_fail with
  | Facts.Forbidden { status = 403 } -> ()
  | _ -> failf "403 without an exhausted limit or retry-after is forbidden"

let test_rate_limit_waits_for_reset () =
  let base_path = ready_base_path ~token:"gho_reader" in
  let reset_at = now () +. 600. in
  let limited =
    Ok
      { Pulls.status = 403
      ; body = {|{"message":"API rate limit exceeded"}|}
      ; rate_limit_remaining = Some 0
      ; rate_limit_reset = Some reset_at
      ; retry_after_s = None
      }
  in
  let http_post, calls, _ = counting_stub limited in
  let first = Pulls.refresh ~now ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:Facts.initial in
  let before_reset () = reset_at -. 1. in
  let second = Pulls.refresh ~now:before_reset ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:first in
  Alcotest.(check int) "no call before GitHub's reset" 1 !calls;
  (match masc_pulls second with
   | Facts.Pulls_failed { failure = Facts.Rate_limited { reset_at = Some at }; _ } ->
     Alcotest.(check (float 0.)) "the reset time stands" reset_at at
   | _ -> failf "the limit must stay on screen until its reset");
  let after_reset () = reset_at in
  let _third = Pulls.refresh ~now:after_reset ~http_post ~config:(Masc.Workspace.default_config base_path) ~previous:second in
  Alcotest.(check int) "asked again at the reset" 2 !calls

(* --- Author, mergeable, Keeper join (join by the newest
   single-parent commit's author, because a Keeper leaves the branch once its
   pull request is open and a merge commit's author only brought the base in) --- *)

let no_commit_node ~number =
  Printf.sprintf
    {|{"number":%d,"isDraft":false,
       "reviewDecision":null,"mergeable":"UNKNOWN",
       "authored":{"nodes":[]},"head":{"nodes":[]}}|}
    number

let test_author_and_mergeable_decode () =
  let body =
    page
      ~has_next:false
      ~cursor:None
      [ pull_node ~number:1 ~draft:false ~review:"null" ~rollup:"null" ()
      ; pull_node
          ~author:"null"
          ~mergeable:{|"mergeable":"CONFLICTING",|}
          ~number:2
          ~draft:false
          ~review:"null"
          ~rollup:"null"
          ()
      ; pull_node
          ~author:{|{"name":null}|}
          ~number:3
          ~draft:false
          ~review:"null"
          ~rollup:"null"
          ()
      ; no_commit_node ~number:4
      ]
  in
  let http_post, _ = recording_stub [ ok_response body ] in
  let pulls, undecodable = Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> read_or_fail in
  Alcotest.(check int) "every row decodes" 0 undecodable;
  let facts =
    List.map
      (fun (p : Facts.pull_request) ->
        ( p.number
        , p.author
        , match p.mergeable with
          | Facts.Mergeable -> "mergeable"
          | Facts.Conflicting -> "conflicting"
          | Facts.Mergeable_unknown -> "unknown" ))
      pulls
  in
  Alcotest.(check (list (triple int (option string) string)))
    "author name, or none where GitHub gives no node or name"
    [ 1, Some "edgar", "mergeable"
    ; 2, None, "conflicting"
    ; 3, None, "mergeable"
    ; 4, None, "unknown"
    ]
    facts

let test_unknown_mergeable_or_missing_author_is_counted () =
  let body =
    page
      ~has_next:false
      ~cursor:None
      [ pull_node
          ~mergeable:{|"mergeable":"SOMETHING_NEW",|}
          ~number:1
          ~draft:false
          ~review:"null"
          ~rollup:"null"
          ()
      ; pull_node ~mergeable:"" ~number:2 ~draft:false ~review:"null" ~rollup:"null" ()
      ; {|{"number":3,"isDraft":false,
          "reviewDecision":null,"mergeable":"MERGEABLE",
          "authored":{"nodes":[{"commit":{"parents":{"totalCount":1}}}]},
          "head":{"nodes":[{"commit":{"statusCheckRollup":null}}]}}|}
      ; pull_node ~author:"{}" ~number:4 ~draft:false ~review:"null" ~rollup:"null" ()
      ; pull_node ~number:5 ~draft:false ~review:"null" ~rollup:"null" ()
      ]
  in
  let http_post, _ = recording_stub [ ok_response body ] in
  let pulls, undecodable = Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> read_or_fail in
  Alcotest.(check int)
    "an unknown mergeable word, a missing mergeable, a missing author or name key are counted"
    4
    undecodable;
  Alcotest.(check (list int)) "none of them is shown as a known state" [ 5 ]
    (List.map (fun (p : Facts.pull_request) -> p.number) pulls)

(* The head is a merge commit (GitHub's Update branch, an updater Keeper, a
   local [git merge origin/main]): the author is the commit under it that has
   one parent, while the check state stays the head's. *)
let authored_node ~parents ~author =
  Printf.sprintf {|{"commit":{"parents":{"totalCount":%d},"author":{"name":%S}}}|} parents author

let merge_head_node ~number ~authored ~head_rollup =
  Printf.sprintf
    {|{"number":%d,"isDraft":false,
       "reviewDecision":null,"mergeable":"MERGEABLE",
       "authored":{"nodes":[%s]},
       "head":{"nodes":[{"commit":{"statusCheckRollup":%s}}]}}|}
    number
    (String.concat "," authored)
    head_rollup

let test_a_merge_commit_head_keeps_the_writing_keeper () =
  let body =
    page
      ~has_next:false
      ~cursor:None
      [ merge_head_node
          ~number:1
          ~authored:
            [ authored_node ~parents:1 ~author:"older-keeper"
            ; authored_node ~parents:1 ~author:"edgar"
            ; authored_node ~parents:2 ~author:"merging-keeper"
            ]
          ~head_rollup:(rollup_json [ "IN_PROGRESS", 1 ])
      ; merge_head_node
          ~number:2
          ~authored:
            [ authored_node ~parents:1 ~author:"edgar"
            ; authored_node ~parents:2 ~author:"jeong-sik"
            ; authored_node ~parents:2 ~author:"merging-keeper"
            ]
          ~head_rollup:(rollup_json [ "FAILURE", 1 ])
      ; merge_head_node
          ~number:3
          ~authored:
            [ authored_node ~parents:2 ~author:"merging-keeper"
            ; authored_node ~parents:2 ~author:"merging-keeper"
            ]
          ~head_rollup:"null"
      ]
  in
  let http_post, _ = recording_stub [ ok_response body ] in
  let pulls, undecodable = Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> read_or_fail in
  Alcotest.(check int) "every row decodes" 0 undecodable;
  let keepers = [ "edgar"; "older-keeper"; "merging-keeper"; "jeong-sik" ] in
  let facts =
    List.map
      (fun (p : Facts.pull_request) ->
        ( p.number
        , Facts.keeper_of_author ~keepers p
        , match p.checks with
          | Facts.Checks_passing -> "passing"
          | Facts.Checks_failing -> "failing"
          | Facts.Checks_running -> "running"
          | Facts.Checks_none -> "none" ))
      pulls
  in
  Alcotest.(check (list (triple int (option string) string)))
    "the Keeper under the merge commits, and the head's check state"
    [ 1, Some "edgar", "running"
    ; 2, Some "edgar", "failing"
    ; 3, None, "none"
    ]
    facts

let test_the_query_reads_head_checks_and_an_author_window () =
  let seen = ref None in
  let http_post ~url:_ ~token:_ ~body =
    seen := Some body;
    ok_response (page ~has_next:false ~cursor:None [])
  in
  let _ = Pulls.read_repository ~now ~http_post ~token:"t" "o/r" in
  match !seen with
  | Some (`Assoc fields) ->
    let query =
      match List.assoc_opt "query" fields with
      | Some (`String query) -> query
      | _ -> failf "no query"
    in
    let contains needle =
      let n = String.length needle and h = String.length query in
      let rec at i = i + n <= h && (String.sub query i n = needle || at (i + 1)) in
      at 0
    in
    Alcotest.(check bool) "checks come from the head commit" true
      (contains "head: commits(last: 1)");
    Alcotest.(check bool) "the check counts by state are asked for, not the rollup state" true
      (contains "checkRunCountsByState { state count }"
       && contains "statusContextCountsByState { state count }"
       && not (contains "statusCheckRollup { state"));
    Alcotest.(check bool) "the author window reads each commit's parent count" true
      (contains "parents { totalCount }");
    Alcotest.(check bool) "the title and the head object id are asked for" true
      (contains "title headRefOid");
    Alcotest.(check bool) "the last review of each account is asked for with its commit" true
      (contains "latestReviews(first: 10)" && contains "commit { oid }" && contains "hasNextPage");
    (match List.assoc_opt "variables" fields with
     | Some (`Assoc vars) ->
       Alcotest.(check bool) "the window size is sent" true
         (match List.assoc_opt "authorWindow" vars with
          | Some (`Int size) -> size > 1
          | _ -> false)
     | _ -> failf "no variables")
  | _ -> failf "no request was sent"

let pull ~number ~author =
  { Facts.repo_slug = "jeong-sik/masc"
  ; number
  ; draft = false
  ; checks = Facts.Checks_none
  ; review = Facts.Review_none
  ; mergeable = Facts.Mergeable
  ; author
  ; title = None
  ; head_oid = None
  ; reviews = Facts.Reviews_not_read
  }

let test_join_is_exact () =
  let keepers = [ "edgar"; "lucia" ] in
  let join author = Facts.keeper_of_author ~keepers (pull ~number:1 ~author) in
  Alcotest.(check (option string)) "exact name" (Some "edgar") (join (Some "edgar"));
  Alcotest.(check (option string)) "case differs" None (join (Some "Edgar"));
  Alcotest.(check (option string)) "a person" None (join (Some "jeong-sik"));
  Alcotest.(check (option string)) "no author" None (join None)

let pulls_json snapshot =
  let json = Facts.snapshot_to_yojson snapshot in
  let open Yojson.Safe.Util in
  ( member "keepers" json
  , json |> member "repositories" |> to_list |> List.concat_map (fun entry ->
      entry |> member "pulls" |> member "pulls" |> to_list) )

let snapshot_with ~keepers pulls =
  { Facts.initial with
    keepers
  ; repositories =
      [ { Facts.repository_id = "masc"
        ; url = "https://github.com/jeong-sik/masc.git"
        ; slug = Some "jeong-sik/masc"
        ; pulls = Facts.Pulls_read { observed_at = now (); pulls; undecodable = 0 }
        }
      ]
  }

let test_json_shape () =
  let snapshot =
    snapshot_with
      ~keepers:(Facts.Keepers_listed [ "edgar" ])
      [ pull ~number:1 ~author:(Some "edgar")
      ; { (pull ~number:2 ~author:(Some "Edgar")) with mergeable = Facts.Conflicting }
      ; { (pull ~number:3 ~author:None) with mergeable = Facts.Mergeable_unknown }
      ]
  in
  let keepers, rows = pulls_json snapshot in
  Alcotest.(check string) "keeper list state" {|{"state":"listed"}|} (Yojson.Safe.to_string keepers);
  let open Yojson.Safe.Util in
  let fields row = row |> member "author", row |> member "keeper", row |> member "mergeable" in
  let expected =
    [ `String "edgar", `String "edgar", `String "mergeable"
    ; `String "Edgar", `Null, `String "conflicting"
    ; `Null, `Null, `String "unknown"
    ]
  in
  List.iter2
    (fun row (author, keeper, mergeable) ->
      let a, k, m = fields row in
      Alcotest.(check string) "author" (Yojson.Safe.to_string author) (Yojson.Safe.to_string a);
      Alcotest.(check string) "keeper" (Yojson.Safe.to_string keeper) (Yojson.Safe.to_string k);
      Alcotest.(check string) "mergeable" (Yojson.Safe.to_string mergeable) (Yojson.Safe.to_string m))
    rows
    expected;
  Alcotest.(check (list string))
    "row keys"
    [ "repo_slug"; "number"; "draft"; "checks"; "review"; "mergeable"
    ; "author"; "keeper"; "title"; "head_oid"; "head_review"; "reviews" ]
    (keys (List.hd rows))

(* A Keeper directory that cannot be listed: the snapshot says so instead of
   reading as an empty Keeper list. *)
let test_unreadable_keeper_list_is_visible () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  let base_path = temp_base_path () in
  register base_path;
  let config = Masc.Workspace.default_config base_path in
  let keepers_dir = Masc.Workspace.keepers_runtime_dir config in
  mkdir_p keepers_dir;
  Unix.chmod keepers_dir 0o000;
  let snapshot =
    Fun.protect
      ~finally:(fun () -> Unix.chmod keepers_dir 0o700)
      (fun () -> Pulls.refresh ~now ~http_post:never_called ~config ~previous:Facts.initial)
  in
  (match snapshot.keepers with
   | Facts.Keepers_list_failed _ -> ()
   | Facts.Keepers_listed _ -> failf "an unreadable Keeper directory must not read as an empty Keeper list"
   | Facts.Keepers_not_listed -> failf "a refresh must list the Keepers");
  let open Yojson.Safe.Util in
  let keepers = Facts.snapshot_to_yojson snapshot |> member "keepers" in
  Alcotest.(check string) "state" "list_failed" (keepers |> member "state" |> to_string);
  Alcotest.(check bool) "the reason is carried" true (keepers |> member "reason" |> to_string <> "")

(* [.masc] is read-only and holds no [keepers] directory, so listing the
   Keepers fails to create that directory and raises. The refresh still
   returns and publishes the repositories it read. *)
let test_a_raising_keeper_list_does_not_drop_the_refresh () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_base_path () in
  register base_path;
  let config = Masc.Workspace.default_config base_path in
  let masc_dir = Masc.Workspace.masc_dir config in
  Alcotest.(check bool) "fixture: no keepers directory yet" false
    (Sys.file_exists (Masc.Workspace.keepers_runtime_dir config));
  Unix.chmod masc_dir 0o500;
  let snapshot =
    Fun.protect
      ~finally:(fun () -> Unix.chmod masc_dir 0o700)
      (fun () ->
        (match Masc.Keeper_meta_store.keeper_names_result config with
         | _ -> failf "the fixture must make the Keeper list read raise"
         | exception (Eio.Cancel.Cancelled _ as e) -> raise e
         | exception _ -> ());
        Pulls.refresh
          ~now
          ~http_post:never_called
          ~config
          ~previous:(snapshot_with ~keepers:(Facts.Keepers_listed [ "edgar" ]) []))
  in
  (match snapshot.keepers with
   | Facts.Keepers_list_failed reason ->
     Alcotest.(check bool) "the reason names the raise" true
       (String.starts_with ~prefix:"keeper list read raised" reason)
   | Facts.Keepers_listed _ -> failf "the previous Keeper list must not stand after a raise"
   | Facts.Keepers_not_listed -> failf "a refresh must list the Keepers");
  Alcotest.(check bool) "the rows are this refresh's" true
    (Option.is_none snapshot.repositories_error);
  match pulls_by_id snapshot with
  | [ ("masc", Facts.Pulls_not_read); ("mirror", Facts.Pulls_not_github) ] -> ()
  | _ -> failf "the registered repositories must be published beside the failed Keeper list"

(* The repository list cannot be read: the previous rows stand, and the
   Keeper list is still read for this refresh. *)
let test_unread_repositories_still_list_keepers () =
  let base_path = temp_base_path () in
  write_file (Config_dir_resolver.repositories_toml_path ~base_path) "not = [toml";
  let previous =
    snapshot_with ~keepers:Facts.Keepers_not_listed [ pull ~number:1 ~author:(Some "edgar") ]
  in
  let snapshot =
    Pulls.refresh
      ~now
      ~http_post:never_called
      ~config:(Masc.Workspace.default_config base_path)
      ~previous
  in
  Alcotest.(check bool) "the rows are marked old" true (Option.is_some snapshot.repositories_error);
  Alcotest.(check int) "the previous rows stand" 1 (List.length snapshot.repositories);
  match snapshot.keepers with
  | Facts.Keepers_listed [] -> ()
  | Facts.Keepers_listed _ -> failf "this workspace persists no Keeper"
  | Facts.Keepers_list_failed reason -> failf "the Keeper list must be read: %s" reason
  | Facts.Keepers_not_listed -> failf "the previous Keeper state must not stand"

(* While the list is unread, a pull whose author is a Keeper's name is not
   called that Keeper's; the snapshot state is what says the join is off. *)
let test_unlisted_keepers_join_nothing () =
  let _, rows =
    pulls_json
      (snapshot_with
         ~keepers:(Facts.Keepers_list_failed "keeper directory unreadable")
         [ pull ~number:1 ~author:(Some "edgar") ])
  in
  match rows with
  | [ row ] ->
    Alcotest.(check bool) "no keeper while unlisted" true (Yojson.Safe.Util.member "keeper" row = `Null)
  | _ -> failf "expected one pull request"

(* A Keeper whose name GitHub reports as a pull request's author. *)
let authoring_keeper = "edgar"

let test_persisted_keeper_is_joined () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = ready_base_path ~token:"gho_reader" in
  let config = Masc.Workspace.default_config base_path in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String authoring_keeper ]) with
    | Ok fixture -> fixture
    | Error detail -> failf "meta fixture: %s" detail
  in
  (match Masc.Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> failf "keeper meta persistence failed: %s" detail);
  let author name = Printf.sprintf {|{"name":%S}|} name in
  let node ~number name =
    pull_node ~author:(author name) ~number ~draft:false ~review:"null" ~rollup:"null" ()
  in
  let body =
    page
      ~has_next:false
      ~cursor:None
      [ node ~number:1 authoring_keeper; node ~number:2 (String.capitalize_ascii authoring_keeper) ]
  in
  let http_post, _, _ = counting_stub (ok_response body) in
  let snapshot = Pulls.refresh ~now ~http_post ~config ~previous:Facts.initial in
  (match snapshot.keepers with
   | Facts.Keepers_listed names ->
     Alcotest.(check (list string)) "the persisted Keeper" [ authoring_keeper ] names
   | _ -> failf "a persisted Keeper must be listed");
  let _, rows = pulls_json snapshot in
  Alcotest.(check (list string))
    "only the exact author name is a Keeper"
    [ Yojson.Safe.to_string (`String authoring_keeper); "null" ]
    (List.map (fun row -> Yojson.Safe.to_string (Yojson.Safe.Util.member "keeper" row)) rows)

let test_github_slug () =
  let github = Pulls.default_github_host in
  List.iter
    (fun (host, remote, expected) ->
      let label = Printf.sprintf "%s @@ %s" remote host in
      Alcotest.(check (option string)) label expected (Pulls.github_slug_of_remote ~host remote))
    [ github, "https://github.com/jeong-sik/masc.git", Some "jeong-sik/masc"
    ; github, "git@github.com:jeong-sik/wkbl.git", Some "jeong-sik/wkbl"
    ; github, "ssh://git@github.com/jeong-sik/figma-mcp", Some "jeong-sik/figma-mcp"
    ; github, "https://gitlab.example/o/r.git", None
    ; github, "https://github.com/only-owner", None
    ; enterprise_host, "https://ghe.example/o/r.git", Some "o/r"
    ; enterprise_host, "git@ghe.example:o/r.git", Some "o/r"
    ; enterprise_host, "ssh://git@ghe.example/o/r.git", Some "o/r"
    ; enterprise_host, "https://github.com/jeong-sik/masc.git", None
    ; github, "https://ghe.example/o/r.git", None
    ; github, "https://GitHub.com/jeong-sik/masc.git", Some "jeong-sik/masc"
    ; "GHE.EXAMPLE", "git@ghe.example:o/r.git", Some "o/r"
    ; enterprise_host, "ssh://git@GHE.example/Owner/Repo.git", Some "Owner/Repo"
    ; enterprise_host, "https://ghe.example.evil/o/r.git", None
    ; enterprise_host, "https://ghe.exampl/o/r.git", None
    ];
  Alcotest.(check (option string))
    "the default host is github.com"
    (Some "jeong-sik/masc")
    (Pulls.github_slug_of_remote "https://github.com/jeong-sik/masc.git")

(* A Lane Add-on's github_pulls grant reads through the same reader: the
   reader Keeper's token, the configured endpoint, and the [owner/repo] of
   the registered remote. *)
let test_lane_addon_github_posts_as_the_reader () =
  let base_path = ready_base_path ~token:"gho_from_file" in
  let config = Masc.Workspace.default_config base_path in
  let http_post, calls, tokens = counting_stub (ok_response {|{"data":{"viewer":{"login":"reader"}}}|}) in
  (match Pulls.lane_addon_github ~now ~http_post ~config ~repository_id:"masc" with
   | Ok session ->
     Alcotest.(check (pair string string))
       "the registered remote's owner and name" ("jeong-sik", "masc")
       (session.Masc.Lane_addon_records.owner, session.Masc.Lane_addon_records.name);
     (match session.Masc.Lane_addon_records.post (`Assoc [ "query", `String "{ viewer { login } }" ]) with
      | Ok json ->
        Alcotest.(check bool) "the answer is the response JSON" true (Yojson.Safe.Util.member "data" json <> `Null)
      | Error detail -> failf "a 200 answer must be read: %s" detail);
     Alcotest.(check int) "one call" 1 !calls;
     Alcotest.(check (list string)) "with the reader's token" [ "gho_from_file" ] !tokens
   | Error detail -> failf "a ready reader must give a session: %s" detail);
  let refused answer =
    match Pulls.lane_addon_github ~now ~http_post:(fun ~url:_ ~token:_ ~body:_ -> answer) ~config ~repository_id:"masc" with
    | Ok session -> Result.is_error (session.Masc.Lane_addon_records.post (`Assoc []))
    | Error _ -> false
  in
  Alcotest.(check bool) "GraphQL errors are not an answer" true
    (refused (ok_response {|{"errors":[{"message":"boom"}]}|}));
  Alcotest.(check bool) "a refused token is not an answer" true
    (refused (Ok { Pulls.status = 401; body = {|{"message":"Bad credentials"}|}; rate_limit_remaining = None
                   ; rate_limit_reset = None; retry_after_s = None }));
  Alcotest.(check bool) "a body that is not JSON is not an answer" true (refused (ok_response "<html>"));
  Alcotest.(check bool) "an unregistered repository has no session" true
    (Result.is_error (Pulls.lane_addon_github ~now ~http_post:never_called ~config ~repository_id:"nope"))

let test_rest_paths () =
  let sent = ref [] in
  let http_get ~url ~token:_ =
    sent := url :: !sent;
    ok_response "{}"
  in
  let http_post ~url ~token ~body:_ = http_get ~url ~token in
  let get config path = Pulls.rest_get ~http_get ~config ~path in
  let post config path = Pulls.rest_post ~http_post ~config ~path ~body:(`Assoc []) in
  let config = Masc.Workspace.default_config (ready_base_path ~token:"fixture") in
  let runs = "/repos/example/project/actions/runs?head_sha=abc&per_page=10&page=2" in
  let hooks = "/repos/example/project/hooks" in
  Alcotest.(check bool) "GET succeeds" true (Result.is_ok (get config runs));
  Alcotest.(check bool) "POST succeeds" true (Result.is_ok (post config hooks));
  Alcotest.(check (list string)) "paths and query strings are unchanged"
    [ "https://api.github.com" ^ runs; "https://api.github.com" ^ hooks ]
    (List.rev !sent);
  sent := [];
  let no_reader = Masc.Workspace.default_config (temp_base_path ()) in
  let check_rejected request reader path =
    match request reader path with
    | Error (Pulls.Rest_transport_failed _) -> ()
    | Ok _ | Error (Pulls.Reader_not_ready _ | Pulls.Reader_host_not_github _) ->
      failf "expected path rejection before reader lookup for %S" path
  in
  List.iter
    (fun path ->
      check_rejected get config path;
      check_rejected post config path;
      check_rejected get no_reader path;
      check_rejected post no_reader path)
    [ ""; "repos/example/project"; "/" ^ hooks; "/repos/a b"; hooks ^ "\t"; hooks ^ "\127" ];
  Alcotest.(check (list string)) "no requests for invalid paths" [] !sent

let test_lane_addon_github_without_a_reader_has_no_session () =
  let base_path = temp_base_path () in
  register base_path;
  Alcotest.(check bool) "no token file, no session" true
    (Result.is_error
       (Pulls.lane_addon_github ~now ~http_post:never_called ~config:(Masc.Workspace.default_config base_path)
          ~repository_id:"masc"))


(* --- Title, head object id and the last review of each account --- *)

let column_node ~number columns =
  Printf.sprintf
    {|{"number":%d,"isDraft":false,%s
       "reviewDecision":null,"mergeable":"MERGEABLE",
       "authored":{"nodes":[{"commit":{"parents":{"totalCount":1},"author":{"name":"edgar"}}}]},
       "head":{"nodes":[{"commit":{"statusCheckRollup":{"contexts":{"checkRunCountsByState":[{"state":"SUCCESS","count":1}],"statusContextCountsByState":[]}}}}]}}|}
    number
    columns

let read_one body =
  let http_post, _ = recording_stub [ ok_response body ] in
  Pulls.read_repository ~now ~http_post ~token:"t" "o/r" |> read_or_fail

let test_title_head_and_latest_reviews_decode () =
  let columns =
    {|"title":"fix: a thing","headRefOid":"aaaa1111",
      "latestReviews":{"pageInfo":{"hasNextPage":false},"nodes":[
        {"state":"APPROVED","author":{"__typename":"User","login":"edgar"},"commit":{"oid":"aaaa1111"}},
        {"state":"COMMENTED","author":{"__typename":"Bot","login":"review-bot"},"commit":{"oid":"bbbb2222"}},
        {"state":"CHANGES_REQUESTED","author":null,"commit":null},
        {"state":"SOMETHING_NEW","author":{"__typename":"Organization","login":"acme"},"commit":{"oid":"aaaa1111"}}]},|}
  in
  let pulls, undecodable =
    read_one (page ~has_next:false ~cursor:None [ column_node ~number:1 columns ])
  in
  Alcotest.(check int) "the row stands" 0 undecodable;
  match pulls with
  | [ pull ] ->
    Alcotest.(check (option string)) "title" (Some "fix: a thing") pull.title;
    Alcotest.(check (option string)) "head object id" (Some "aaaa1111") pull.head_oid;
    Alcotest.(check bool) "the four reviews, each with its account, state and commit" true
      (pull.reviews
       = Facts.Reviews_read
           { reviews =
               [ { reviewer = Facts.Actor_user "edgar"
                 ; verdict = Facts.Verdict_approved
                 ; commit_oid = Some "aaaa1111"
                 }
               ; { reviewer = Facts.Actor_bot "review-bot"
                 ; verdict = Facts.Verdict_commented
                 ; commit_oid = Some "bbbb2222"
                 }
               ; { reviewer = Facts.Actor_absent
                 ; verdict = Facts.Verdict_changes_requested
                 ; commit_oid = None
                 }
               ; { reviewer = Facts.Actor_other { typename = Some "Organization"; login = Some "acme" }
                 ; verdict = Facts.Verdict_unrecognized "SOMETHING_NEW"
                 ; commit_oid = Some "aaaa1111"
                 }
               ]
           ; truncated = false
           });
    Alcotest.(check bool) "one review is on the head commit" true
      (Facts.head_review_of pull = Facts.Reviewed_on_head)
  | _ -> failf "expected one pull request"

let test_unreadable_columns_keep_the_row () =
  let body =
    page
      ~has_next:false
      ~cursor:None
      [ column_node ~number:1
          {|"title":"kept","headRefOid":"h1",
            "latestReviews":{"pageInfo":{"hasNextPage":false},"nodes":[{"author":null,"commit":null}]},|}
      ; column_node ~number:2 ""
      ; column_node ~number:3 {|"title":"t3","headRefOid":"h3","latestReviews":null,|}
      ; column_node ~number:4
          {|"title":"t4","headRefOid":"h4","latestReviews":{"nodes":[]},|}
      ]
  in
  let pulls, undecodable = read_one body in
  Alcotest.(check int) "a column this reader cannot read does not drop the row" 0 undecodable;
  Alcotest.(check (list int)) "all four rows stand" [ 1; 2; 3; 4 ]
    (List.map (fun (p : Facts.pull_request) -> p.number) pulls);
  List.iter
    (fun (p : Facts.pull_request) ->
      Alcotest.(check bool)
        (Printf.sprintf "#%d: no readable review list is not an empty one" p.number)
        true
        (p.reviews = Facts.Reviews_not_read))
    pulls;
  match pulls with
  | [ first; second; _; _ ] ->
    Alcotest.(check (option string)) "a review without a state keeps the other columns" (Some "kept")
      first.title;
    Alcotest.(check (option string)) "an absent title is None" None second.title;
    Alcotest.(check (option string)) "an absent head object id is None" None second.head_oid
  | _ -> failf "expected four pull requests"

let head_review_name = function
  | Facts.Reviewed_on_head -> "reviewed_on_head"
  | Facts.Not_reviewed_on_head -> "not_reviewed_on_head"
  | Facts.Review_history_incomplete -> "review_history_incomplete"
  | Facts.Head_review_unknown -> "unknown"

let test_head_review_is_decided_by_the_commit_alone () =
  let review commit_oid =
    { Facts.reviewer = Facts.Actor_user "u"; verdict = Facts.Verdict_commented; commit_oid }
  in
  let read ~truncated reviews = Facts.Reviews_read { reviews; truncated } in
  let case name ~head_oid ~reviews expected =
    let pull = { (pull ~number:1 ~author:None) with head_oid; reviews } in
    Alcotest.(check string) name expected (head_review_name (Facts.head_review_of pull))
  in
  case "a review on the head" ~head_oid:(Some "h") ~reviews:(read ~truncated:false [ review (Some "h") ])
    "reviewed_on_head";
  case "a review on the head in a cut list" ~head_oid:(Some "h")
    ~reviews:(read ~truncated:true [ review (Some "old"); review (Some "h") ]) "reviewed_on_head";
  case "reviews of an older commit only" ~head_oid:(Some "h")
    ~reviews:(read ~truncated:false [ review (Some "old") ]) "not_reviewed_on_head";
  case "no review at all" ~head_oid:(Some "h") ~reviews:(read ~truncated:false []) "not_reviewed_on_head";
  case "a review with no commit is not on the head" ~head_oid:(Some "h")
    ~reviews:(read ~truncated:false [ review None ]) "not_reviewed_on_head";
  case "a cut list with none on the head" ~head_oid:(Some "h")
    ~reviews:(read ~truncated:true [ review (Some "old") ]) "review_history_incomplete";
  case "the review list was not read" ~head_oid:(Some "h") ~reviews:Facts.Reviews_not_read "unknown";
  case "the head was not read" ~head_oid:None ~reviews:(read ~truncated:false [ review (Some "h") ])
    "unknown"

let test_json_carries_the_head_and_the_reviews () =
  let reviewed =
    { (pull ~number:1 ~author:None) with
      title = Some "fix: a thing"
    ; head_oid = Some "h"
    ; reviews =
        Facts.Reviews_read
          { reviews =
              [ { reviewer = Facts.Actor_user "edgar"
                ; verdict = Facts.Verdict_approved
                ; commit_oid = Some "h"
                }
              ; { reviewer = Facts.Actor_other { typename = None; login = None }
                ; verdict = Facts.Verdict_unrecognized "SOMETHING_NEW"
                ; commit_oid = Some "old"
                }
              ]
          ; truncated = false
          }
    }
  in
  let unread = pull ~number:2 ~author:None in
  let _, rows = pulls_json (snapshot_with ~keepers:Facts.Keepers_not_listed [ reviewed; unread ]) in
  let open Yojson.Safe.Util in
  match rows with
  | [ first; second ] ->
    Alcotest.(check string) "title" "fix: a thing" (first |> member "title" |> to_string);
    Alcotest.(check string) "head object id" "h" (first |> member "head_oid" |> to_string);
    Alcotest.(check string) "head review" "reviewed_on_head" (first |> member "head_review" |> to_string);
    let latest = first |> member "reviews" |> member "latest" |> to_list in
    Alcotest.(check (list string)) "verdicts" [ "approved"; "unrecognized" ]
      (List.map (fun review -> review |> member "verdict" |> to_string) latest);
    Alcotest.(check (list string)) "the unknown state is shown as sent, the known ones carry none"
      [ "null"; {|"SOMETHING_NEW"|} ]
      (List.map (fun review -> Yojson.Safe.to_string (review |> member "verdict_raw")) latest);
    Alcotest.(check (list string)) "on head" [ "true"; "false" ]
      (List.map (fun review -> Yojson.Safe.to_string (review |> member "on_head")) latest);
    Alcotest.(check string) "an actor of no known type" {|{"kind":"other","typename":null,"login":null}|}
      (Yojson.Safe.to_string (List.nth latest 1 |> member "reviewer"));
    Alcotest.(check string) "an unread row says so, not an empty list" "not_read"
      (second |> member "reviews" |> member "state" |> to_string);
    Alcotest.(check string) "an unread head review is unknown" "unknown"
      (second |> member "head_review" |> to_string);
    Alcotest.(check string) "an absent title is null" "null" (Yojson.Safe.to_string (second |> member "title"))
  | _ -> failf "expected two rows"

let () =
  Alcotest.run
    "server_repository_pulls"
    [ ( "graphql"
      , [ Alcotest.test_case "two pages decode in order" `Quick test_decodes_two_pages
        ; Alcotest.test_case "unknown enum is counted" `Quick test_unknown_enum_is_counted
        ; Alcotest.test_case "a cancelled run is no verdict" `Quick test_a_cancelled_run_is_no_verdict
        ; Alcotest.test_case "unreadable check counts are counted" `Quick
            test_unreadable_check_counts_are_counted
        ; Alcotest.test_case "author and mergeable decode" `Quick test_author_and_mergeable_decode
        ; Alcotest.test_case "title, head and the last reviews decode" `Quick
            test_title_head_and_latest_reviews_decode
        ; Alcotest.test_case "an unreadable column keeps the row" `Quick
            test_unreadable_columns_keep_the_row
        ; Alcotest.test_case "a merge commit head keeps the writing Keeper" `Quick
            test_a_merge_commit_head_keeps_the_writing_keeper
        ; Alcotest.test_case "query reads head checks and an author window" `Quick
            test_the_query_reads_head_checks_and_an_author_window
        ; Alcotest.test_case
            "unknown mergeable or missing author is counted"
            `Quick
            test_unknown_mergeable_or_missing_author_is_counted
        ; Alcotest.test_case
            "not visible is a failure"
            `Quick
            test_not_visible_is_a_failure_not_an_empty_list
        ; Alcotest.test_case "rate limit carries reset" `Quick test_rate_limit_carries_reset
        ] )
    ; ( "reader"
      , [ Alcotest.test_case
            "not declared reads nothing"
            `Quick
            test_reader_not_declared_reads_nothing
        ; Alcotest.test_case
            "a token file that fails its check is named"
            `Quick
            test_a_token_file_that_fails_its_check_is_named
        ; Alcotest.test_case
            "the removed pr_reader key is refused by name"
            `Quick
            test_the_removed_pr_reader_key_is_refused_by_name
        ; Alcotest.test_case "unknown key refused" `Quick test_unknown_key_is_refused
        ; Alcotest.test_case
            "configured endpoint reads its own host"
            `Quick
            test_configured_endpoint_reads_its_own_host
        ; Alcotest.test_case
            "absent endpoint keys keep the github defaults"
            `Quick
            test_absent_endpoint_keys_keep_the_github_defaults
        ; Alcotest.test_case
            "bad endpoint keys are invalid"
            `Quick
            test_bad_endpoint_keys_are_invalid
        ; Alcotest.test_case
            "explicit default host needs no endpoint"
            `Quick
            test_explicit_default_host_needs_no_endpoint
        ; Alcotest.test_case
            "lone endpoint is a proxy for the default host"
            `Quick
            test_lone_endpoint_is_a_proxy_for_the_default_host
        ; Alcotest.test_case
            "host case does not hide the remote"
            `Quick
            test_host_case_does_not_hide_the_remote
        ; Alcotest.test_case "github slug" `Quick test_github_slug
        ; Alcotest.test_case
            "ready reader reads with the token file"
            `Quick
            test_reader_ready_reads_with_the_token_file
        ; Alcotest.test_case
            "a raised refresh marks the rows until the next one returns"
            `Quick
            test_a_raised_refresh_marks_the_rows_until_the_next_one_returns
        ] )
    ; ( "provider limits"
      , [ Alcotest.test_case
            "rejected token is not sent again"
            `Quick
            test_rejected_token_is_not_sent_again
        ; Alcotest.test_case
            "a new endpoint asks about a refused token"
            `Quick
            test_a_new_endpoint_asks_about_a_refused_token
        ; Alcotest.test_case "rate limit waits for reset" `Quick test_rate_limit_waits_for_reset
        ; Alcotest.test_case
            "secondary limit waits for retry-after"
            `Quick
            test_secondary_limit_waits_for_retry_after
        ; Alcotest.test_case "plain 403 is forbidden" `Quick test_plain_403_is_forbidden
        ] )
    ; ( "keeper join"
      , [ Alcotest.test_case "join is exact" `Quick test_join_is_exact
        ; Alcotest.test_case "json shape" `Quick test_json_shape
        ; Alcotest.test_case "head review is decided by the commit alone" `Quick
            test_head_review_is_decided_by_the_commit_alone
        ; Alcotest.test_case "json carries the head and the reviews" `Quick
            test_json_carries_the_head_and_the_reviews
        ; Alcotest.test_case
            "unreadable keeper list is visible"
            `Quick
            test_unreadable_keeper_list_is_visible
        ; Alcotest.test_case
            "a raising keeper list does not drop the refresh"
            `Quick
            test_a_raising_keeper_list_does_not_drop_the_refresh
        ; Alcotest.test_case
            "unread repositories still list keepers"
            `Quick
            test_unread_repositories_still_list_keepers
        ; Alcotest.test_case
            "unlisted keepers join nothing"
            `Quick
            test_unlisted_keepers_join_nothing
        ; Alcotest.test_case "persisted keeper is joined" `Quick test_persisted_keeper_is_joined
        ] )
    ; ( "REST"
      , [ Alcotest.test_case "GET and POST validate paths before lookup" `Quick test_rest_paths ] )
    ; ( "lane add-on reads"
      , [ Alcotest.test_case "posts as the reader" `Quick test_lane_addon_github_posts_as_the_reader
        ; Alcotest.test_case
            "without a reader there is no session"
            `Quick
            test_lane_addon_github_without_a_reader_has_no_session
        ] )
    ]
