module R = Masc.Keeper_secret_redaction

module Execute = struct
  module Redaction = Masc.Keeper_tool_execute_redaction

  let redact_execute_output_with_additional_secret_files
        ~additional_secret_files ~base_path ~keeper_name ~stdout ~stderr =
    Redaction.output
      (Redaction.snapshot ~additional_secret_files ~base_path ~keeper_name)
      ~stdout ~stderr

  let redact_execute_output ~base_path =
    redact_execute_output_with_additional_secret_files ~additional_secret_files:[] ~base_path
end


let temp_dir () =
  let d = Filename.temp_file "keeper_secret_redaction_" "" in
  Unix.unlink d;
  Unix.mkdir d 0o755;
  d

let rec ensure_dir path =
  if path = "" || path = "." || path = "/" then ()
  else if Sys.file_exists path then ()
  else (
    let parent = Filename.dirname path in
    if parent <> path then ensure_dir parent;
    Unix.mkdir path 0o755)

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with
  | _ -> ()

let write_file path content =
  ensure_dir (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) @@ fun () ->
  output_string oc content

let secret_root_default ~base ~keeper_name =
  Filename.concat
    (Filename.concat (Filename.concat base Common.masc_dirname) "secrets")
    (Workspace_utils.safe_filename keeper_name)

let base_secret_root_default ~base = secret_root_default ~base ~keeper_name:"base"

let not_contains label haystack needle =
  Alcotest.(check bool) label false (String_util.contains_substring haystack needle)

let contains label haystack needle =
  Alcotest.(check bool) label true (String_util.contains_substring haystack needle)

let test_snapshot_redacts_env_and_file_values () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "acme-sandbox" in
  let root = secret_root_default ~base ~keeper_name in
  let env_secret = "keeper.secret!" in
  let file_secret = "file.secret!" in
  write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN")
    (env_secret ^ "\n");
  write_file
    (Filename.concat (Filename.concat root "files") "home/keeper/.ssh/id")
    ("header\n" ^ file_secret ^ "\nfooter");
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  let redacted =
    R.redact_text redaction
      ("env=" ^ env_secret ^ " file=" ^ file_secret)
  in
  not_contains "env exact value hidden" redacted env_secret;
  not_contains "file exact value hidden" redacted file_secret;
  contains "redaction marker present" redacted "[REDACTED]"

(* The pattern for a URL would cut this value at its [$(]. *)
let test_an_approval_masks_a_value_whole () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "acme-sandbox" in
  let root = secret_root_default ~base ~keeper_name in
  let secret = "amqp://app:Fake$(x)&pw;9@db.internal/app" in
  write_file (Filename.concat (Filename.concat root "env") "DATABASE_URL") secret;
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  Alcotest.(check string) "the value is gone and the command stays"
    "psql '[REDACTED]' -c 'select 1'; curl -H 'Cookie: [REDACTED]' h; run"
    (R.redact_approval_text redaction
       ("psql '" ^ secret ^ "' -c 'select 1'; curl -H 'Cookie: abc' h; run"))

(* A code a Keeper keeps as a secret can stand in a call as a number. *)
let test_an_approval_masks_a_number () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "acme-sandbox" in
  let root = secret_root_default ~base ~keeper_name in
  write_file (Filename.concat (Filename.concat root "env") "DOOR_CODE") "48291034";
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  Alcotest.(check string) "the code is gone and the count stays"
    {|{"code":"[REDACTED]","count":12}|}
    (Yojson.Safe.to_string
       (R.redact_approval_json redaction
          (`Assoc [ "code", `Int 48291034; "count", `Int 12 ])))

(* A secret saved with Windows line endings reaches a Keeper without the line
   ending, and the redactor masks that value. *)
let test_snapshot_masks_the_value_projection_delivers () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "acme-sandbox" in
  let root = secret_root_default ~base ~keeper_name in
  let secret = "crlf.secret!value" in
  write_file (Filename.concat (Filename.concat root "env") "SERVICE_TOKEN")
    (secret ^ "\r\n");
  let prefix = "SERVICE_TOKEN=" in
  let delivered =
    match
      Masc.Keeper_secret_projection.local_env_for_keeper
        ~host_env:[| "PATH=/usr/bin" |] ~base_path:base ~keeper_name ()
    with
    | Ok (Some env) ->
        Array.to_list env
        |> List.find_map (fun entry ->
             if String.starts_with ~prefix entry
             then
               Some
                 (String.sub entry (String.length prefix)
                    (String.length entry - String.length prefix))
             else None)
    | Ok None | Error _ -> None
  in
  Alcotest.(check (option string)) "delivered without the line ending"
    (Some secret) delivered;
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  not_contains "delivered value hidden"
    (R.redact_text redaction ("token=" ^ secret)) secret

(* The snapshot is memoised per domain on the identity of its source files.
   Unchanged files serve the same compiled patterns; a changed file rebuilds. *)
let test_snapshot_is_reused_until_a_source_changes () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "memo-keeper" in
  let root = secret_root_default ~base ~keeper_name in
  let env_file = Filename.concat (Filename.concat root "env") "GH_TOKEN" in
  let first_secret = "first.secret.value" in
  let second_secret = "second.secret.value" in
  write_file env_file (first_secret ^ "\n");
  let first = R.snapshot ~base_path:base ~keeper_name in
  let again = R.snapshot ~base_path:base ~keeper_name in
  Alcotest.(check bool) "unchanged sources share the compiled patterns" true
    (R.For_testing.shares_compiled_patterns first again);
  (* A different request key is a different entry even over the same files. *)
  let scalars_off =
    R.snapshot_with_additional_secret_files
      ~redact_identity_scalars:false
      ~additional_secret_files:[]
      ~base_path:base
      ~keeper_name
  in
  Alcotest.(check bool) "another request key does not share" false
    (R.For_testing.shares_compiled_patterns first scalars_off);
  (* Appending a value changes the file's size, so the next call rebuilds. *)
  write_file env_file (first_secret ^ "\n" ^ second_secret ^ "\n");
  let rebuilt = R.snapshot ~base_path:base ~keeper_name in
  Alcotest.(check bool) "a changed source rebuilds the snapshot" false
    (R.For_testing.shares_compiled_patterns first rebuilt);
  let redacted = R.redact_text rebuilt ("a=" ^ first_secret ^ " b=" ^ second_secret) in
  not_contains "old value still hidden" redacted first_secret;
  not_contains "new value hidden after rebuild" redacted second_secret;
  (* The stale snapshot keeps redacting what it knew; it never learns more. *)
  contains "stale snapshot does not know the new value"
    (R.redact_text first ("b=" ^ second_secret)) second_secret

(* Jobs a pool worker took to list the source files. Work run in place is not
   counted. *)
let listing_jobs () =
  let open Yojson.Safe.Util in
  let suffix = "snapshot_with_additional_secret_files_waiting" in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
      match member lane json with
      | `Null -> acc
      | lane_json ->
          List.fold_left
            (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
            acc
            (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]

(* The waiting form answers with the calling domain's own snapshot, and sees a
   changed file as the other form does. *)
let test_the_waiting_snapshot_lists_the_files_on_the_pool () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "waiting-keeper" in
  let root = secret_root_default ~base ~keeper_name in
  let env_file = Filename.concat (Filename.concat root "env") "GH_TOKEN" in
  let first_secret = "first.waiting.value" in
  let second_secret = "second.waiting.value" in
  write_file env_file (first_secret ^ "\n");
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool)
  @@ fun () ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  let waiting () =
    R.snapshot_with_additional_secret_files_waiting
      ~redact_identity_scalars:true
      ~additional_secret_files:[]
      ~base_path:base
      ~keeper_name
  in
  let direct () = R.snapshot ~base_path:base ~keeper_name in
  let turn_start () = R.snapshot_waiting ~base_path:base ~keeper_name in
  let first = direct () in
  let jobs_before = listing_jobs () in
  Alcotest.(check bool) "unchanged files give the snapshot this domain holds" true
    (R.For_testing.shares_compiled_patterns first (waiting ()));
  Alcotest.(check int) "the files were listed in one pool job" 1
    (listing_jobs () - jobs_before);
  write_file env_file (first_secret ^ "\n" ^ second_secret ^ "\n");
  let rebuilt = waiting () in
  Alcotest.(check bool) "a changed file rebuilds the snapshot" false
    (R.For_testing.shares_compiled_patterns first rebuilt);
  not_contains "the new value is hidden"
    (R.redact_text rebuilt ("b=" ^ second_secret)) second_secret;
  Alcotest.(check bool) "both forms hold one snapshot" true
    (R.For_testing.shares_compiled_patterns rebuilt (direct ()));
  let jobs_before = listing_jobs () in
  Alcotest.(check bool) "a turn start is given that snapshot too" true
    (R.For_testing.shares_compiled_patterns rebuilt (turn_start ()));
  Alcotest.(check int) "a turn start lists the files in one pool job" 1
    (listing_jobs () - jobs_before);
  let jobs_before = listing_jobs () in
  let stdout, _, _ =
    Execute.redact_execute_output ~base_path:base ~keeper_name
      ~stdout:("c=" ^ second_secret) ~stderr:""
  in
  not_contains "a shell result hides the value" stdout second_secret;
  Alcotest.(check int) "a shell call lists the files in one pool job" 1
    (listing_jobs () - jobs_before)

let test_short_values_are_not_exact_redacted () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "shorty" in
  let root = secret_root_default ~base ~keeper_name in
  write_file (Filename.concat (Filename.concat root "env") "PIN") "1234567";
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  Alcotest.(check string) "short value preserved"
    "pin=1234567"
    (R.redact_text redaction "pin=1234567")

let test_snapshot_redacts_base_secret_values () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let base_root = base_secret_root_default ~base in
  let base_secret = "base.secret!" in
  write_file (Filename.concat (Filename.concat base_root "env") "GH_TOKEN")
    (base_secret ^ "\n");
  let redaction = R.snapshot ~base_path:base ~keeper_name:"fixture-keeper" in
  let redacted = R.redact_text redaction ("token=" ^ base_secret) in
  not_contains "base env exact value hidden" redacted base_secret;
  contains "redaction marker present" redacted "[REDACTED]"

(* RFC a-keeper-has-its-own-slack-app §3.1: a Keeper's own Slack app tokens
   are masked for every Keeper, read as TOML strings, and a file the server
   would refuse is still masked line by line. *)
let test_snapshot_redacts_every_slack_app_file () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let app_token = "xapp-1-A0TERRA-1234567890" in
  let bot_token = "xoxb-terra" in
  write_file
    (Slack_apps.app_file ~base_path:base ~keeper_name:"terra")
    (Printf.sprintf "app_token = \"%s\"\nbot_token = '%s'\n" app_token bot_token);
  let broken_token = "xoxb-broken" in
  write_file
    (Slack_apps.app_file ~base_path:base ~keeper_name:"broken")
    (Printf.sprintf "bot_token = \"%s\"\napp_token = [unclosed\n" broken_token);
  let redaction = R.snapshot ~base_path:base ~keeper_name:"another-keeper" in
  let redacted =
    R.redact_text redaction (String.concat " " [ app_token; bot_token; broken_token ])
  in
  not_contains "app-level token hidden" redacted app_token;
  not_contains "bot token hidden" redacted bot_token;
  not_contains "a refused file's token hidden" redacted broken_token

(* No code reads this file, but a server that ran a shared Slack app still
   has it on disk with live tokens. *)
let test_snapshot_redacts_a_left_shared_slack_token_file () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let app_token = "xapp-1-A0LEFT-1234567890" in
  let bot_token = "xoxb-left-behind" in
  write_file
    (Filename.concat
       (Common.connector_state_dir_of_base ~base_path:base Common.Connector_slack)
       "shared_credentials.toml")
    (Printf.sprintf "app_token = \"%s\"\nbot_token = \"%s\"\n" app_token bot_token);
  let redaction = R.snapshot ~base_path:base ~keeper_name:"any-keeper" in
  let redacted = R.redact_text redaction (app_token ^ " " ^ bot_token) in
  not_contains "app-level token hidden" redacted app_token;
  not_contains "bot token hidden" redacted bot_token

let test_snapshot_redacts_remote_token_without_projecting_it () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "remote-token" in
  let token = "remote.github.token.value" in
  write_file (R.ssh_remote_token_file ~base_path:base ~keeper_name) (token ^ "\n");
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  let redacted = R.redact_text redaction ("token=" ^ token) in
  not_contains "remote token hidden" redacted token;
  contains "remote token marker present" redacted "[REDACTED]";
  match
    Masc.Keeper_secret_projection.local_env_for_keeper
      ~host_env:[| "PATH=/usr/bin" |] ~base_path:base ~keeper_name ()
  with
  | Error error -> Alcotest.fail error
  | Ok None -> Alcotest.fail "scrubbed local env was unexpectedly absent"
  | Ok (Some env) ->
    Alcotest.(check bool) "remote token is not locally projected" false
      (Array.exists (fun entry -> String_util.contains_substring entry token) env)

let test_json_redaction_preserves_shape () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "json" in
  let root = secret_root_default ~base ~keeper_name in
  let env_secret = "json.secret!" in
  write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN")
    env_secret;
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  let json =
    `Assoc
      [ ("content", `String ("token " ^ env_secret));
        ("password", `String "plain-password");
        ("count", `Int 1) ]
  in
  let redacted = R.redact_json redaction json in
  let raw = Yojson.Safe.to_string redacted in
  not_contains "exact value hidden in json" raw env_secret;
  not_contains "sensitive key value hidden" raw "plain-password";
  contains "count preserved" raw {|"count":1|}

(* A secret can be the key, not only the value: a header name, or a parameter
   a tool used as a dict key. Three boundaries call [redact_json] and only one
   used to also redact keys, so the other two emitted the secret (#22941). *)
let test_json_redaction_covers_object_keys () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "json-keys" in
  let root = secret_root_default ~base ~keeper_name in
  let env_secret = "key.secret!" in
  write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") env_secret;
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  let json =
    `Assoc
      [ (env_secret, `String "value under a secret key")
      ; ( "nested"
        , `Assoc [ ("headers", `Assoc [ (env_secret, `String "1") ]) ] )
      ; ("list", `List [ `Assoc [ (env_secret, `Int 2) ] ])
      ; ("kept", `String "not a secret")
      ]
  in
  let raw = Yojson.Safe.to_string (R.redact_json redaction json) in
  not_contains "top-level key redacted" raw env_secret;
  contains "the structure survives" raw {|"kept":"not a secret"|};
  contains "the value under the redacted key survives" raw "value under a secret key";
  contains "the nested int survives" raw "2"
;;

let test_execute_output_redaction_uses_keeper_snapshot () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "execute" in
  let root = secret_root_default ~base ~keeper_name in
  let stdout_secret = "stdout.secret!" in
  let stderr_secret = "stderr.secret!" in
  write_file (Filename.concat (Filename.concat root "env") "STDOUT_TOKEN")
    stdout_secret;
  write_file (Filename.concat (Filename.concat root "env") "STDERR_TOKEN")
    stderr_secret;
  let stdout, stderr, output =
    Execute.redact_execute_output
      ~base_path:base
      ~keeper_name
      ~stdout:("out=" ^ stdout_secret)
      ~stderr:("err=" ^ stderr_secret)
  in
  not_contains "stdout exact value hidden" stdout stdout_secret;
  not_contains "stderr exact value hidden" stderr stderr_secret;
  not_contains "combined output hides stdout secret" output stdout_secret;
  not_contains "combined output hides stderr secret" output stderr_secret;
  contains "stdout marker present" stdout "[REDACTED]";
  contains "stderr marker present" stderr "[REDACTED]"

let masked_on_the_pool () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with
      ~suffix:"Keeper_tool_execute_redaction.output"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

(* A long output is masked by a pool worker and a short one where it is. Both
   read the same as an output masked with no pool. *)
let test_long_execute_output_is_masked_on_the_pool () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "execute-long" in
  let root = secret_root_default ~base ~keeper_name in
  let secret = "long.output.secret!" in
  write_file (Filename.concat (Filename.concat root "env") "LONG_TOKEN") secret;
  let printed bytes =
    let line = "key=" ^ secret ^ " sk-abcdefghijklmnopqrstuvwx\n" in
    String.concat "" (List.init ((bytes / String.length line) + 1) (fun _ -> line))
  in
  let mask (stdout, stderr) =
    Execute.redact_execute_output ~base_path:base ~keeper_name ~stdout ~stderr
  in
  let short = printed 64, printed 64 in
  let long = printed Safe_ops.json_parse_offload_min_bytes, printed 64 in
  let masked = Alcotest.(triple string string string) in
  let short_alone = mask short and long_alone = mask long in
  Eio_main.run @@ fun env ->
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  let before = masked_on_the_pool () in
  Alcotest.check masked "a short output reads the same" short_alone (mask short);
  Alcotest.(check int) "and stays off the pool" before (masked_on_the_pool ());
  let (stdout, _, output) as long_masked = mask long in
  Alcotest.check masked "a long output reads the same" long_alone long_masked;
  Alcotest.(check int) "and is masked on the pool" (before + 1) (masked_on_the_pool ());
  not_contains "the Keeper's own value is hidden" output secret;
  not_contains "a token of a known shape is hidden" output "sk-abcdefghijkl";
  contains "the marker is in its place" stdout "key=[REDACTED]"

let test_stream_redaction_hides_secret_across_chunks () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "stream" in
  let root = secret_root_default ~base ~keeper_name in
  let secret = "chunk.boundary.secret" in
  write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") secret;
  let state =
    R.snapshot ~base_path:base ~keeper_name |> R.create_stream_state
  in
  let first = R.redact_stream_chunk state "prefix chunk.boundary." in
  let second = R.redact_stream_chunk state "secret suffix\nnext" in
  let trailing = R.redact_stream_finish state in
  Alcotest.(check string) "unterminated line is withheld" "" first;
  not_contains "joined secret is hidden" second secret;
  contains "joined line has marker" second "[REDACTED]";
  Alcotest.(check string) "final unterminated line is emitted" "next" trailing

let test_execute_output_redacts_github_hosts_scalar () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let token = "classic-token-without-structural-prefix" in
  let hosts = Filename.concat base "hosts.yml" in
  write_file hosts
    ("github.com:\n  user: keeper-user\n  oauth_token: " ^ token ^ "\n");
  let stdout, stderr, output =
    Execute.redact_execute_output_with_additional_secret_files
      ~additional_secret_files:[ hosts ]
      ~base_path:base
      ~keeper_name:"github-output"
      ~stdout:("token=" ^ token)
      ~stderr:""
  in
  not_contains "GitHub token hidden from stdout" stdout token;
  not_contains "GitHub token hidden from combined output" output token;
  Alcotest.(check string) "empty stderr remains empty" "" stderr;
  contains "GitHub token redaction marker present" stdout "[REDACTED]"

(* The bare token is what a command prints and what gh sends, whatever stands
   behind it in the file. *)
let test_execute_output_redacts_a_token_with_a_comment_behind_it () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let token = "classic-token-without-structural-prefix" in
  let hosts = Filename.concat base "hosts.yml" in
  write_file hosts
    ("github.com: # work\n  user: keeper-user\n  oauth_token: " ^ token ^ " # new\n");
  let stdout, _stderr, _output =
    Execute.redact_execute_output_with_additional_secret_files
      ~additional_secret_files:[ hosts ]
      ~base_path:base
      ~keeper_name:"github-comment"
      ~stdout:(token ^ "\n")
      ~stderr:""
  in
  Alcotest.(check string) "only the mask is left" "[REDACTED]\n" stdout

let test_stream_redacts_github_hosts_scalar_across_chunks () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let token = "github-token-split-across-chunks" in
  let hosts = Filename.concat base "hosts.yml" in
  write_file hosts ("github.com:\n  oauth_token: " ^ token ^ "\n");
  let state =
    R.snapshot_with_additional_secret_files
      ~redact_identity_scalars:true
      ~additional_secret_files:[ hosts ]
      ~base_path:base
      ~keeper_name:"github-stream"
    |> R.create_stream_state
  in
  let first = R.redact_stream_chunk state "github-token-split-" in
  let second = R.redact_stream_chunk state "across-chunks\n" in
  Alcotest.(check string) "partial token is withheld" "" first;
  not_contains "streamed GitHub token is hidden" second token;
  contains "streamed GitHub token marker present" second "[REDACTED]"

(* 2026-08-29: scalar mining masked a GitHub account name (public in every
   repo URL) as [REDACTED] throughout chat text. The identity half is now a
   switch; the credential half never turns off. *)
let test_identity_scalar_toggle_leaves_credentials_masked () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let account = "anyang-keepers" in
  let token = "gho_toggle-still-masked-token" in
  let hosts = Filename.concat base "hosts.yml" in
  write_file hosts
    ("github.com:\n  user: " ^ account ^ "\n  oauth_token: " ^ token ^ "\n");
  let redact ~identity text =
    R.redact_text
      (R.snapshot_with_additional_secret_files
         ~redact_identity_scalars:identity
         ~additional_secret_files:[ hosts ]
         ~base_path:base
         ~keeper_name:"github-toggle")
      text
  in
  let url = "https://github.com/" ^ account ^ "/practice/branches" in
  contains "identity on masks the account name"
    (redact ~identity:true url) "[REDACTED]";
  Alcotest.(check string)
    "identity off shows the account name"
    url
    (redact ~identity:false url);
  not_contains "the token stays masked with identity on"
    (redact ~identity:true ("token=" ^ token)) token;
  not_contains "the token stays masked with identity off"
    (redact ~identity:false ("token=" ^ token)) token

let test_credential_shaped_keys_always_mine_their_scalar () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let secret_value = "a-very-opaque-credential" in
  let hosts = Filename.concat base "creds.yml" in
  write_file hosts
    ("service:\n  api_token: " ^ secret_value ^ "\n  user: plain-login\n");
  let redaction =
    R.snapshot_with_additional_secret_files
      ~redact_identity_scalars:false
      ~additional_secret_files:[ hosts ]
      ~base_path:base
      ~keeper_name:"github-toggle"
  in
  not_contains "a credential-shaped key mines even with identity off"
    (R.redact_text redaction ("value=" ^ secret_value))
    secret_value

(* The promise the identity switch rests on: a credential-shaped key masks with
   identity mining off. Each spelling here was NOT credential-shaped before the
   marker list was widened, so with the identity default now off they would
   have gone out in chat text and tool output verbatim. *)
let test_credential_markers_cover_the_common_spellings () =
  List.iter
    (fun key ->
      let base = temp_dir () in
      Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
      let secret_value = "opaque-" ^ key in
      let creds = Filename.concat base "creds.yml" in
      write_file creds
        ("service:\n  " ^ key ^ ": " ^ secret_value ^ "\n  user: plain-login\n");
      let redaction =
        R.snapshot_with_additional_secret_files
          ~redact_identity_scalars:false
          ~additional_secret_files:[ creds ]
          ~base_path:base
          ~keeper_name:"marker-coverage"
      in
      not_contains
        (Printf.sprintf "%s masks with identity mining off" key)
        (R.redact_text redaction ("value=" ^ secret_value))
        secret_value)
    [ "api_key"
    ; "apikey"
    ; "access_key"
    ; "private_key"
    ; "ssh_key"
    ; "auth"
    ; "authorization"
    ; "bearer"
    ; "cookie"
    ; "session_id"
    ; "signature"
    ]

(* And the other half stays true: an identity key is not credential-shaped, so
   with the switch off its value reaches the reader. This is the behaviour the
   default now ships. *)
let test_identity_key_is_visible_with_the_switch_off () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let creds = Filename.concat base "hosts.yml" in
  (* Both values clear [min_secret_len] = 8, so each is mined or skipped on
     what its key says rather than on being too short to notice. *)
  write_file creds
    "github.com:\n  user: octocat-operator\n  oauth_token: tok-abcdefghij\n";
  let redaction =
    R.snapshot_with_additional_secret_files
      ~redact_identity_scalars:false
      ~additional_secret_files:[ creds ]
      ~base_path:base
      ~keeper_name:"identity-visible"
  in
  let rendered =
    R.redact_text redaction "user=octocat-operator token=tok-abcdefghij"
  in
  Alcotest.(check bool) "the account name survives" true
    (String_util.contains_substring_ci rendered "octocat-operator");
  not_contains "the token does not" rendered "tok-abcdefghij"

(* hosts.yml is a mapping, not a list of secrets. Its host line, its login
   line and its protocol line are not secret values, so an SSH remote that
   spells the host and a colon, or a pull request head that spells the login
   and a colon, reads as it was written. *)
let test_hosts_mapping_lines_are_not_secret_values () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let token = "hosts-mapping-fixture-token" in
  let hosts = Filename.concat base "hosts.yml" in
  write_file hosts
    (String.concat "\n"
       [ "github.com:"
       ; "    users:"
       ; "        octocat-operator:"
       ; "            oauth_token: " ^ token
       ; "    git_protocol: https"
       ; "    oauth_token: " ^ token
       ; "    user: octocat-operator"
       ; "" ]);
  let redaction =
    R.snapshot_with_additional_secret_files
      ~redact_identity_scalars:false
      ~additional_secret_files:[ hosts ]
      ~base_path:base
      ~keeper_name:"hosts-mapping"
  in
  List.iter
    (fun text ->
      Alcotest.(check string) "a mapping line is not a secret value" text
        (R.redact_text redaction text))
    [ "git@github.com:owner/repo.git"
    ; "octocat-operator:main"
    ; "git_protocol: https"
    ];
  Alcotest.(check string) "the token is masked where it is printed"
    "oauth_token: [REDACTED]"
    (R.redact_text redaction ("oauth_token: " ^ token))

let test_stream_emits_bounded_unterminated_output () =
  let input = String.make 200_000 'x' in
  let state = R.create_stream_state R.empty in
  let emitted = R.redact_stream_chunk state input in
  let trailing = R.redact_stream_finish state in
  Alcotest.(check bool) "long line streams before finish" true
    (String.length emitted > 0);
  Alcotest.(check bool) "only a bounded suffix remains" true
    (String.length trailing < 10_000);
  Alcotest.(check string) "streaming preserves ordinary bytes" input
    (emitted ^ trailing)

(* A 9,000-byte line of Hangul crosses the first bounded flush at byte 8,192;
   the old cut kept 4,096 bytes, the middle of a syllable. Each emitted piece
   reaches its reader as a separate string, so each one must decode. *)
let test_stream_bounded_flush_keeps_characters_whole () =
  let hangul = String.concat "" (List.init 3_000 (fun _ -> "\xea\xb0\x80")) in
  let state = R.create_stream_state R.empty in
  let pieces = List.init 3 (fun _ -> R.redact_stream_chunk state hangul) in
  let trailing = R.redact_stream_finish state in
  Alcotest.(check bool) "the line streams before finish" true
    (List.exists (fun piece -> String.length piece > 0) pieces);
  List.iteri
    (fun index piece ->
       Alcotest.(check bool)
         (Printf.sprintf "piece %d decodes as UTF-8" index)
         true
         (String_util.is_valid_utf8 piece))
    (pieces @ [ trailing ]);
  Alcotest.(check string) "no byte is lost across the pieces"
    (String.concat "" [ hangul; hangul; hangul ])
    (String.concat "" pieces ^ trailing)

let test_stream_emits_carriage_return_progress () =
  let state = R.create_stream_state R.empty in
  let emitted = R.redact_stream_chunk state "step 1\rstep 2\rpartial" in
  Alcotest.(check string) "carriage-return records stream immediately"
    "step 1\rstep 2\r"
    emitted;
  Alcotest.(check string) "partial progress remains for finish" "partial"
    (R.redact_stream_finish state)

let test_stream_redacts_secret_crossing_bounded_flush () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "bounded-crossing" in
  let root = secret_root_default ~base ~keeper_name in
  let secret = "bounded.flush.secret.value" in
  write_file (Filename.concat (Filename.concat root "env") "TOKEN") secret;
  let state = R.snapshot ~base_path:base ~keeper_name |> R.create_stream_state in
  let body = String.make 4_090 'x' ^ secret ^ String.make 5_000 'y' in
  let first = R.redact_stream_chunk state body in
  let emitted = first ^ R.redact_stream_chunk state "\n" in
  let trailing = R.redact_stream_finish state in
  Alcotest.(check bool) "bounded line emits before its terminator" true
    (String.length first > 0);
  not_contains "secret crossing the bounded cut is hidden" (emitted ^ trailing) secret;
  contains "crossing secret leaves a marker" (emitted ^ trailing) "[REDACTED]"

(* The stream looks a value up by the byte it starts with. Values that share
   that byte, one of them inside another, and a value whose first byte is not
   ASCII are masked as [redact_text] masks them, in a long line without an end
   and in text that arrives a byte at a time. *)
let test_stream_finds_each_value_by_its_first_byte () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "first-byte" in
  let env = Filename.concat (secret_root_default ~base ~keeper_name) "env" in
  let values =
    [ "SHORT", "samebyte.one"
    ; "LONGER", "samebyte.one.and.more"
    ; "OTHER", "samebyte.two"
    ; "HANGUL", "\xea\xb0\x80\xeb\x82\x98\xeb\x8b\xa4"
    ]
  in
  List.iter (fun (name, value) -> write_file (Filename.concat env name) value) values;
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  let streamed ~mode chunks =
    let state = R.create_stream_state ~mode redaction in
    let released = List.map (R.redact_stream_chunk state) chunks in
    String.concat "" released ^ R.redact_stream_finish state
  in
  List.iter
    (fun (name, value) ->
       let around = " samebyte.none " ^ value ^ " same " in
       (* The first bounded release ends at byte 4,096, inside the value. *)
       let line = String.make 4_075 '.' ^ around ^ String.make 9_000 '.' in
       let masked = R.redact_text redaction line in
       contains (name ^ " is masked in the whole text") masked "[REDACTED] same ";
       Alcotest.(check string)
         (name ^ " in a long line")
         masked
         (streamed ~mode:R.Line_buffered [ line ]);
       Alcotest.(check string)
         (name ^ " a byte at a time")
         (R.redact_text redaction around)
         (streamed ~mode:R.Token_incremental
            (List.init (String.length around) (fun i -> String.make 1 around.[i]))))
    values

let test_stream_bounds_overlapping_repeated_secret () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "bounded-overlap" in
  let root = secret_root_default ~base ~keeper_name in
  let secret = "aaaaaaaa" in
  write_file (Filename.concat (Filename.concat root "env") "TOKEN") secret;
  let state = R.snapshot ~base_path:base ~keeper_name |> R.create_stream_state in
  let emitted = R.redact_stream_chunk state (String.make 200_000 'a') in
  let trailing = R.redact_stream_finish state in
  Alcotest.(check bool) "overlapping secret stream emits before finish" true
    (String.length emitted > 0);
  Alcotest.(check bool) "overlapping secret leaves a bounded suffix" true
    (String.length trailing < 10_000);
  not_contains "repeated secret bytes do not escape" (emitted ^ trailing) secret;
  contains "repeated secret produces markers" emitted "[REDACTED]"

(* [Keeper_stream_text_redaction] over provider stream events. *)
module Stream_text = Masc.Keeper_stream_text_redaction

let delta index delta = Agent_core.Types.ContentBlockDelta { index; delta }
let text_delta index text = delta index (Agent_core.Types.TextDelta text)

(* What a reader of one channel receives: the forwarded deltas, in order. *)
let forwarded select events =
  events
  |> List.filter_map (function
    | Agent_core.Types.ContentBlockDelta { delta; _ } -> select delta
    | _ -> None)
  |> String.concat ""

let forwarded_text =
  forwarded (function Agent_core.Types.TextDelta text -> Some text | _ -> None)

let forwarded_thinking =
  forwarded (function Agent_core.Types.ThinkingDelta text -> Some text | _ -> None)

let forwarded_tool_arguments =
  forwarded (function Agent_core.Types.InputJsonDelta text -> Some text | _ -> None)

let with_exact_secret ~keeper_name secret f =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name in
  write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") (secret ^ "\n");
  f (R.snapshot ~base_path:base ~keeper_name)

let feed stream events = List.concat_map (Stream_text.on_event stream) events

let without_headers events = List.filter (function
  | Agent_core.Types.ContentBlockStart _ -> false | _ -> true) events

(* Two Codex [item/agentMessage/delta] chunks, each holding half of a secret.
   Redacting each delta on its own saw no exact value in either half. *)
let test_stream_text_redacts_an_exact_secret_split_across_deltas () =
  let secret = "split-across-two-deltas-0123" in
  with_exact_secret ~keeper_name:"stream-text-exact" secret @@ fun redaction ->
  let first = "use split-across-" and second = "two-deltas-0123 for the push" in
  Alcotest.(check string) "the first half alone passes plain redaction" first
    (R.redact_text redaction first);
  Alcotest.(check string) "the second half alone passes plain redaction" second
    (R.redact_text redaction second);
  let events =
    feed (Stream_text.create redaction)
      [ text_delta 0 first
      ; text_delta 0 second
      ; Agent_core.Types.ContentBlockStop { index = 0 }
      ]
  in
  Alcotest.(check string) "the reader receives the text with the secret replaced"
    "use [REDACTED] for the push" (forwarded_text events);
  not_contains "no part of the secret is forwarded" (forwarded_text events)
    "two-deltas-0123";
  match List.rev events with
  | Agent_core.Types.ContentBlockStop { index = 0 } :: _ -> ()
  | _ -> Alcotest.fail "the block stop follows the text it released"

(* A pattern split before its body: [ghp_] alone has no body to match and the
   body alone has no prefix. *)
let test_stream_text_redacts_a_pattern_split_across_deltas () =
  let first = "use ghp_" and second = "abcDEF123456789xyz now\n" in
  Alcotest.(check string) "the body alone passes plain redaction" second
    (R.redact_text R.empty second);
  let events =
    feed (Stream_text.create R.empty) [ text_delta 0 first; text_delta 0 second ]
  in
  Alcotest.(check string) "the finished line arrives redacted" "use [REDACTED] now\n"
    (forwarded_text events)

let test_stream_text_redacts_split_thinking_and_tool_arguments () =
  let secret = "reasoning-split-secret-7788" in
  with_exact_secret ~keeper_name:"stream-text-channels" secret @@ fun redaction ->
  let events =
    feed (Stream_text.create redaction)
      [ delta 0 (Agent_core.Types.ThinkingDelta "I will pass reasoning-split-")
      ; delta 0 (Agent_core.Types.ThinkingDelta "secret-7788 to the command")
      ; Agent_core.Types.ContentBlockStop { index = 0 }
      ; Agent_core.Types.ContentBlockStart
          { index = 1
          ; content_type = "tool_use"
          ; tool_id = Some "call-1"
          ; tool_name = Some "Execute"
          }
      ; delta 1 (Agent_core.Types.InputJsonDelta "{\"command\":\"echo reasoning-split-")
      ; delta 1 (Agent_core.Types.InputJsonDelta "secret-7788\"}")
      ; Agent_core.Types.ContentBlockStop { index = 1 }
      ]
  in
  Alcotest.(check string) "thinking is redacted across its deltas"
    "I will pass [REDACTED] to the command" (forwarded_thinking events);
  Alcotest.(check string) "tool arguments are redacted across their deltas"
    "{\"command\":\"echo [REDACTED]\"}" (forwarded_tool_arguments events)

(* Tool-call arguments are JSON text on every surface an operator reads, and
   a JSON string spells a quote and a backslash as escapes. The value as
   written did not match that spelling, so it was readable there (#53444). *)
let quoted_secret = {|ab"cd\ef-quoted-value|}
let quoted_secret_in_json = {|ab\"cd\\ef-quoted-value|}

let test_exact_value_is_masked_in_printed_json () =
  with_exact_secret ~keeper_name:"json-spelling" quoted_secret @@ fun redaction ->
  let printed =
    Yojson.Safe.to_string
      (`Assoc [ "command", `String ("echo " ^ quoted_secret ^ " done") ])
  in
  contains "the printed arguments spell the value with escapes" printed
    quoted_secret_in_json;
  Alcotest.(check string) "the printed arguments carry the mark and stay JSON"
    {|{"command":"echo [REDACTED] done"}|}
    (R.redact_text redaction printed);
  Alcotest.(check string) "the value as written is masked as before"
    "echo [REDACTED] done"
    (R.redact_text redaction ("echo " ^ quoted_secret ^ " done"));
  let copy = R.copy_for_current_domain redaction in
  Alcotest.(check bool) "a copy for another domain holds the same values" true
    (R.same_policy redaction copy);
  Alcotest.(check string) "and masks the printed arguments too"
    {|{"command":"echo [REDACTED] done"}|}
    (R.redact_text copy printed)

(* A Slack or Discord table becomes Markdown while the message is decoded, so
   these characters stand behind backslashes when the Keeper's values are
   looked for. *)
let test_exact_value_is_masked_in_a_connector_table () =
  let secret = "cell_value|with*marks" in
  with_exact_secret ~keeper_name:"cell-spelling" secret @@ fun redaction ->
  let table = Connector_markdown.table ~header:[ "key" ] ~rows:[ [ secret ] ] |> Option.get in
  not_contains "the cell does not hold the value as written" table secret;
  Alcotest.(check string) "the cell carries the mark" "| key |\n| --- |\n| [REDACTED] |"
    (R.redact_text redaction table)

(* Each line of at least eight bytes is a value of its own. A shorter line is
   covered only by the whole value, and printed JSON spells the whole value
   with its line breaks escaped. *)
let test_printed_json_keeps_no_short_line_of_a_value () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "json-spelling-lines" in
  let root = secret_root_default ~base ~keeper_name in
  let value = "first-line-of-the-value\nshort\nlast-line-of-the-value" in
  write_file (Filename.concat (Filename.concat root "files") "home/keeper/value") value;
  let redaction = R.snapshot ~base_path:base ~keeper_name in
  Alcotest.(check string) "no line of the value is left in the printed JSON"
    {|{"content":"[REDACTED]"}|}
    (R.redact_text redaction
       (Yojson.Safe.to_string (`Assoc [ "content", `String value ])))

(* The bounded flush of a long line has its own matcher, so the escaped
   spelling is checked there as well: the value sits across the cut. *)
let test_stream_redacts_an_escaped_secret_crossing_bounded_flush () =
  with_exact_secret ~keeper_name:"bounded-json-spelling" quoted_secret @@ fun redaction ->
  let state = R.create_stream_state redaction in
  let body = String.make 4_090 'x' ^ quoted_secret_in_json ^ String.make 5_000 'y' in
  let first = R.redact_stream_chunk state body in
  let emitted = first ^ R.redact_stream_chunk state "\n" in
  let trailing = R.redact_stream_finish state in
  Alcotest.(check bool) "the bounded line emits before its terminator" true
    (String.length first > 0);
  not_contains "the escaped value crossing the bounded cut is hidden"
    (emitted ^ trailing) quoted_secret_in_json;
  contains "it leaves a marker" (emitted ^ trailing) "[REDACTED]"

(* Control characters a JSON string writes in six bytes each, in an order
   that does not repeat. The order matters to the matcher: while the text
   repeats the first bytes of a value, every start offset in that run is still
   a candidate, and [Re] keeps a thread for each of them in each DFA state it
   builds. Memory then grows with the square of the run: one byte repeated
   4,000 times took about 1.2 GB, and 20,000 times does not fit a CI runner. *)
let six_byte_control_characters ~length =
  let alphabet =
    "\001\002\003\004\005\006\007\011\014\015\016\017\018\019\020\021\022\023\024\025\026\027\028\029\030\031"
  in
  let state = ref 53_524 in
  String.init length (fun _ ->
    state := ((!state * 1_103_515_245) + 12_345) land 0x3fff_ffff;
    alphabet.[(!state lsr 12) mod String.length alphabet])

(* A JSON string writes a control character in six bytes, so the spelling of
   a value made of them is six times the value. The longest exact value is
   what an unterminated line keeps back. Held as an exact value, this
   spelling would keep back 120,000 bytes for a secret file of 20,000, and a
   file at the 64 KiB limit would keep back six times that limit. *)
let test_stream_keeps_back_the_value_and_not_a_longer_spelling () =
  let value = six_byte_control_characters ~length:20_000 in
  Alcotest.(check int) "the JSON spelling is six bytes for each byte" 120_000
    (String.length (Yojson.Safe.to_string (`String value)) - 2);
  with_exact_secret ~keeper_name:"bounded-spelling-size" value @@ fun redaction ->
  Alcotest.(check string) "the value as written is masked" "a [REDACTED] b"
    (R.redact_text redaction ("a " ^ value ^ " b"));
  let line = String.make 30_000 'x' in
  let state = R.create_stream_state redaction in
  let emitted = R.redact_stream_chunk state line in
  let trailing = R.redact_stream_finish state in
  Alcotest.(check bool) "a line longer than the value is released before its end" true
    (String.length emitted > 0);
  Alcotest.(check string) "and its bytes are kept" line (emitted ^ trailing)

(* A provider streams the arguments as JSON text, and a delta can end inside
   an escape: the first one below stops after the backslash. *)
let test_stream_text_redacts_an_escaped_secret_in_tool_arguments () =
  with_exact_secret ~keeper_name:"stream-text-json-spelling" quoted_secret
  @@ fun redaction ->
  let events =
    feed (Stream_text.create redaction)
      [ Agent_core.Types.ContentBlockStart
          { index = 0
          ; content_type = "tool_use"
          ; tool_id = Some "call-1"
          ; tool_name = Some "Execute"
          }
      ; delta 0 (Agent_core.Types.InputJsonDelta {|{"command":"echo ab\|})
      ; delta 0 (Agent_core.Types.InputJsonDelta {|"cd\\ef-quoted-value"}|})
      ; Agent_core.Types.ContentBlockStop { index = 0 }
      ]
  in
  Alcotest.(check string) "the arguments arrive with the escaped value replaced"
    {|{"command":"echo [REDACTED]"}|} (forwarded_tool_arguments events)

(* Provider chunks can cut a Hangul syllable in two. Text with no secret comes
   out incrementally as soon as each UTF-8 codepoint completes, never emitting
   a partial codepoint and never waiting for a newline or stop reason. *)
let test_stream_text_passes_korean_through_whole () =
  with_exact_secret ~keeper_name:"stream-text-korean" "unrelated-secret-value-5550"
  @@ fun redaction ->
  let first_line = "안녕하세요, 키퍼입니다.\n" in
  let korean = first_line ^ "비밀이 없는 문장은 그대로예요" in
  let cut_in_a_syllable = 7 in
  let second_cut = String.length korean - 5 in
  let stream = Stream_text.create redaction in
  let first_events =
    Stream_text.on_event stream (text_delta 0 (String.sub korean 0 cut_in_a_syllable))
  in
  Alcotest.(check string) "complete syllables before the mid-syllable cut stream immediately"
    "안녕" (forwarded_text first_events);
  let rest_before_stop =
    feed stream
      [ text_delta 0 (String.sub korean cut_in_a_syllable (second_cut - cut_in_a_syllable))
      ; text_delta 0 (String.sub korean second_cut (String.length korean - second_cut))
      ]
  in
  Alcotest.(check string) "all safe text including the trailing line without newline streams before stop"
    korean (forwarded_text (first_events @ rest_before_stop));
  let after_stop =
    Stream_text.on_event stream
      (Agent_core.Types.MessageDelta {stop_reason=Some Agent_core.Types.EndTurn; usage=None})
  in
  Alcotest.(check string) "nothing remains withheld at stop" "" (forwarded_text after_stop)

let test_stream_text_releases_held_text_in_order () =
  with_exact_secret ~keeper_name:"stream-text-order" "before-the-tool-secret"
  @@ fun redaction ->
  let stream = Stream_text.create redaction in
  Alcotest.(check int) "a potential secret prefix is held" 0
    (List.length (without_headers (Stream_text.on_event stream (text_delta 0 "before-the-tool"))));
  (match Stream_text.on_event stream Agent_core.Types.Ping with
   | [ Agent_core.Types.Ping ] -> ()
   | _ -> Alcotest.fail "a ping passes without releasing held text");
  (match
     Stream_text.on_event stream
       (Agent_core.Types.ContentBlockStop { index = 0 })
   with
   | [ Agent_core.Types.ContentBlockDelta
         { index = 0; delta = Agent_core.Types.TextDelta "before-the-tool" }
     ; Agent_core.Types.ContentBlockStop { index = 0 }
     ] -> ()
   | _ -> Alcotest.fail "the model block's own stop releases its held text before later tools");
  let (_ : Agent_core.Types.sse_event list) =
    Stream_text.on_event stream (text_delta 0 "before-the")
  in
  (match Stream_text.flush stream with
   | [ Agent_core.Types.ContentBlockDelta
         { index = 0; delta = Agent_core.Types.TextDelta "before-the" }
     ] -> ()
   | _ -> Alcotest.fail "flush releases what a stream without a stop still held");
  Alcotest.(check int) "nothing is held after a flush" 0
    (List.length (Stream_text.flush stream))

let test_stream_text_releases_under_the_scope_it_arrived_in () =
  with_exact_secret ~keeper_name:"stream-text-scope" "scope-one-secret"
  @@ fun redaction ->
  let stream = Stream_text.Scoped.create redaction in
  Alcotest.(check int) "a potential secret prefix is held" 0
    (List.length (without_headers
      (List.map snd (Stream_text.Scoped.on_event stream ~stream_scope:1 (text_delta 0 "scope-one")))));
  match
    Stream_text.Scoped.on_event stream ~stream_scope:2
      (Agent_core.Types.MessageStart { id = "m2"; model = "model"; usage = None })
  with
  | [ (1, Agent_core.Types.ContentBlockDelta
          { index = 0; delta = Agent_core.Types.TextDelta "scope-one" })
    ; (2, Agent_core.Types.MessageStart _)
    ] -> ()
  | _ -> Alcotest.fail "held text is released under its own scope before the next one"

(* The parts of a call are held to its stop. When the next attempt starts before
   it, they go out as a part of the attempt they came from. The value is fake. *)
let test_held_arguments_go_out_under_the_scope_they_arrived_in () =
  with_exact_secret ~keeper_name:"arguments-scope" "scope-one-secret" @@ fun redaction ->
  let stream = Stream_text.Scoped.create redaction in
  let part text = delta 1 (Agent_core.Types.InputJsonDelta text) in
  let on_event stream_scope event = Stream_text.Scoped.on_event stream ~stream_scope event in
  let start id = Agent_core.Types.MessageStart { id; model = "model"; usage = None } in
  let released = function
    | [ (1, Agent_core.Types.ContentBlockDelta { index = 1; delta = InputJsonDelta shown })
      ; (2, Agent_core.Types.MessageStart _)
      ] -> shown
    | _ -> Alcotest.fail "the parts go out under their own scope before the next one"
  in
  Alcotest.(check int) "the parts of a call are held" 0
    (List.length
       (List.concat_map (on_event 1)
          [ part {|{"command":"tool --pass|}; part {|word 'fakepw|} ]));
  Alcotest.(check string) "one text, with its value hidden"
    {|{"command":"tool --password '[REDACTED]|} (released (on_event 2 (start "m2")));
  Alcotest.(check int) "the next attempt starts its own call" 0
    (List.length (on_event 2 (part {|{"path":"a.txt"}|})));
  match on_event 2 (Agent_core.Types.ContentBlockStop { index = 1 }) with
  | [ (2, Agent_core.Types.ContentBlockDelta { index = 1; delta = InputJsonDelta shown })
    ; (2, Agent_core.Types.ContentBlockStop { index = 1 })
    ] -> Alcotest.(check string) "nothing of the first is in it" {|{"path":"a.txt"}|} shown
  | _ -> Alcotest.fail "the call of the next attempt goes out at its stop"

let test_overlapping_content_keeps_its_own_redaction () =
  let secret = "overlapping-private-value-4850" in
  with_exact_secret ~keeper_name:"overlapping-content" secret @@ fun redaction ->
  let stream = Stream_text.create redaction in
  let header = Agent_core.Types.MessageStart {id="same-response"; model="fixture"; usage=None} in
  let prefix = "overlapping-" and suffix = "private-value-4850" in
  let events1 = feed stream
    [ header
    ; text_delta 0 prefix
    ; delta 1 (Agent_core.Types.ThinkingDelta prefix)
    ; delta 2 (Agent_core.Types.InputJsonDelta ({|{"secret":"|} ^ prefix))
    ; Agent_core.Types.ContentBlockStart
        {index=3;content_type="tool_use";tool_id=Some "other";tool_name=Some "Read"}
    ; delta 3 (Agent_core.Types.InputJsonSnapshot "{}")
    ; Agent_core.Types.ContentBlockStop {index=3}
    ; header
    ] in
  Alcotest.(check string) "unrelated block events and header replay cannot release text" "" (forwarded_text events1);
  Alcotest.(check string) "nor reasoning" "" (forwarded_thinking events1);
  Alcotest.(check string) "nor the arguments of a call that is not written to its end" ""
    (forwarded_tool_arguments events1);
  let events2 = feed stream
    [ delta 2 (Agent_core.Types.InputJsonDelta (suffix ^ {|"}|}))
    ; Agent_core.Types.ContentBlockStop {index=2}
    ] in
  Alcotest.(check string) "completed tool arguments reconstruct with the secret masked"
    {|{"secret":"[REDACTED]"}|} (forwarded_tool_arguments (events1 @ events2));
  Alcotest.(check string) "tool stop does not release the model prefix" "" (forwarded_text events2);
  let events = feed stream [text_delta 0 suffix; Agent_core.Types.ContentBlockStop {index=0}] in
  Alcotest.(check string) "text's own stop sees its whole secret" "[REDACTED]" (forwarded_text events);
  Alcotest.(check string) "text stop leaves reasoning held" "" (forwarded_thinking events);
  let events = feed stream [delta 1 (Agent_core.Types.ThinkingDelta suffix); Agent_core.Types.MessageStop] in
  Alcotest.(check string) "terminal releases the remaining complete reasoning" "[REDACTED]" (forwarded_thinking events);
  Alcotest.(check int) "terminal leaves nothing to replay" 0 (List.length (Stream_text.flush stream))

let test_argument_snapshot_replaces_only_its_pending_channel () =
  let secret = "snapshot-private-value-5832" in
  with_exact_secret ~keeper_name:"snapshot-ownership" secret @@ fun redaction ->
  let stream = Stream_text.create redaction in
  let events = feed stream
    [text_delta 0 "snapshot-private-";
     delta 1 (Agent_core.Types.InputJsonDelta "snapshot-private-");
     delta 1 (Agent_core.Types.InputJsonSnapshot ("{\"secret\":\"" ^ secret ^ "\"}"))] in
  Alcotest.(check string) "snapshot does not release unrelated text" "" (forwarded_text events);
  Alcotest.(check string) "superseded held argument prefix is never published" "" (forwarded_tool_arguments events);
  (match without_headers events with
   | [Agent_core.Types.ContentBlockDelta {index=1;delta=InputJsonSnapshot snapshot}] ->
       Alcotest.(check string) "whole replacement is redacted" "{\"secret\":\"[REDACTED]\"}" snapshot
   | _ -> Alcotest.fail "only the authoritative argument snapshot is published");
  let events = feed stream [text_delta 0 "value-5832"; Agent_core.Types.MessageStop] in
  Alcotest.(check string) "other channel survived the snapshot" "[REDACTED]" (forwarded_text events);
  Alcotest.(check string) "terminal cannot restore the discarded argument tail" "" (forwarded_tool_arguments events)

let test_argument_snapshot_masks_the_secrets_of_its_command () =
  with_exact_secret ~keeper_name:"snapshot-command" "exact-private-value-7731" @@ fun redaction ->
  let shown command =
    let stream = Stream_text.create redaction in
    let snapshot = Yojson.Safe.to_string (`Assoc [ "command", `String command ]) in
    match without_headers (feed stream [ delta 1 (Agent_core.Types.InputJsonSnapshot snapshot) ]) with
    | [ Agent_core.Types.ContentBlockDelta { index = 1; delta = InputJsonSnapshot shown } ] -> shown
    | _ -> Alcotest.fail "one snapshot is published"
  in
  let command = "AUTH=\"Bearer abc123fakefake\" tool --password fakepw99 --retry 3 && DB_PASSWORD=fakepw88 deploy" in
  Alcotest.(check string) "the three values are masked and the command stays"
    (Yojson.Safe.to_string
       (`Assoc [ "command", `String "AUTH=\"Bearer [REDACTED]\" tool --password [REDACTED] --retry 3 && DB_PASSWORD=[REDACTED] deploy" ]))
    (shown command);
  let before_header =
    shown "tool --password fakepw99 exact-private-value-7731 -H 'Authorization: Bearer abc123fakefake' && run1" in
  List.iter (not_contains "a secret in front of a header is masked too" before_header)
    [ "fakepw99"; "exact-private-value-7731"; "abc123fakefake" ];
  not_contains "what the log rule hides behind a header stays hidden" before_header "run1"

(* The provider cuts the arguments anywhere, also between a flag and its value
   and inside a value. The values are fake. *)
let test_arguments_in_parts_mask_the_secrets_of_their_command () =
  with_exact_secret ~keeper_name:"parts-command" "exact-private-value-7731" @@ fun redaction ->
  let print command = Yojson.Safe.to_string (`Assoc [ "command", `String command; "timeout_sec", `Int 5 ]) in
  let whole = print "AUTH=\"Bearer abc123fakefake\" tool --password fakepw99 --retry 3 && DB_PASSWORD=fakepw88 deploy \"줄\"" in
  let expected = print "AUTH=\"Bearer [REDACTED]\" tool --password [REDACTED] --retry 3 && DB_PASSWORD=[REDACTED] deploy \"줄\"" in
  let part text = delta 1 (Agent_core.Types.InputJsonDelta text) in
  let stop = Agent_core.Types.ContentBlockStop { index = 1 } in
  let check_parts label parts =
    let stream = Stream_text.create redaction in
    let before = feed stream (List.map part parts) in
    Alcotest.(check int) (label ^ ": nothing goes out before the stop") 0 (List.length before);
    match Stream_text.on_event stream stop with
    | [ Agent_core.Types.ContentBlockDelta { index = 1; delta = InputJsonDelta shown }
      ; Agent_core.Types.ContentBlockStop { index = 1 } ] ->
      Alcotest.(check string) label expected shown
    | _ -> Alcotest.fail (label ^ ": one delta and the stop")
  in
  for cut = 0 to String.length whole do
    check_parts (Printf.sprintf "cut at %d" cut)
      [ String.sub whole 0 cut; String.sub whole cut (String.length whole - cut) ]
  done;
  check_parts "one byte at a time" (List.map (String.make 1) (List.of_seq (String.to_seq whole)));
  let stream = Stream_text.create redaction in
  let two_calls =
    feed stream
      [ delta 1 (Agent_core.Types.InputJsonDelta {|{"command":"tool --password |})
      ; delta 2 (Agent_core.Types.InputJsonDelta {|{"path":|})
      ; delta 2 (Agent_core.Types.InputJsonDelta {|"a.txt"}|})
      ; Agent_core.Types.ContentBlockStop { index = 2 }
      ]
  in
  Alcotest.(check string) "the stop of one call releases that call alone" {|{"path":"a.txt"}|}
    (forwarded_tool_arguments two_calls);
  let cut_off =
    feed stream
      [ delta 1 (Agent_core.Types.InputJsonDelta "fakepw99 && ru"); Agent_core.Types.MessageStop ]
  in
  Alcotest.(check string) "a call the stream cuts off hides the value too"
    {|{"command":"tool --password [REDACTED] && ru|} (forwarded_tool_arguments cut_off);
  Alcotest.(check int) "nothing is left" 0 (List.length (Stream_text.flush stream))

let test_authored_content_preserves_cross_channel_positions () =
  let secret = "order-sensitive-secret-8204" in
  with_exact_secret ~keeper_name:"ordered-redaction" secret @@ fun redaction ->
  let contents events = List.filter_map (function
    | Agent_core.Types.ContentBlockDelta {index; delta=TextDelta text} -> Some (index,"text",text)
    | ContentBlockDelta {index; delta=ThinkingDelta text} -> Some (index,"thinking",text)
    | _ -> None) events in
  let check_order label input expected =
    let stream = Stream_text.create redaction in
    let events = feed stream (input @ [Agent_core.Types.MessageStop]) in
    Alcotest.(check (list (triple int string string))) label expected (contents events) in
  check_order "later completed text cannot overtake an earlier unfinished block"
    [text_delta 0 "first "; text_delta 1 "second\n";
     Agent_core.Types.ContentBlockStop {index=0}]
    [0,"text","first "; 1,"text","second\n"];
  check_order "text on both sides of thinking retains its original positions"
    [text_delta 0 "A "; delta 1 (Agent_core.Types.ThinkingDelta "R\n"); text_delta 0 "B\n"]
    [0,"text","A "; 1,"thinking","R\n"; 0,"text","B\n"];
  check_order "a split mask cannot move surrounding words across reasoning"
    [text_delta 0 "left order-sensitive-";
     delta 1 (Agent_core.Types.ThinkingDelta "R\n");
     text_delta 0 "secret-8204 right\n"]
    [0,"text","left "; 0,"text","[REDACTED]"; 1,"thinking","R\n"; 0,"text"," right\n"];
  let korean = "한" in
  check_order "a split UTF8 scalar belongs to its first source byte"
    [text_delta 0 (String.sub korean 0 1);
     delta 1 (Agent_core.Types.ThinkingDelta "R\n");
     text_delta 0 (String.sub korean 1 2 ^ "\n")]
    [0,"text",korean; 1,"thinking","R\n"; 0,"text","\n"]

let test_snapshot_stop_follows_its_deferred_content () =
  with_exact_secret ~keeper_name:"snapshot-stop-order" "held-secret-prefix-01"
  @@ fun redaction ->
  let stream = Stream_text.create redaction in
  let before = feed stream
    [text_delta 0 "held-secret-";
     delta 1 (Agent_core.Types.TextSnapshot "visible");
     Agent_core.Types.ContentBlockStop {index=1}] in
  Alcotest.(check int) "neither snapshot nor its stop overtakes earlier held content" 0
    (List.length (without_headers before));
  match Stream_text.on_event stream (Agent_core.Types.ContentBlockStop {index=0}) with
  | [Agent_core.Types.ContentBlockDelta {index=0;delta=TextDelta "held-secret-"};
     ContentBlockDelta {index=1;delta=TextSnapshot "visible"};
     ContentBlockStop {index=1}; ContentBlockStop {index=0}] -> ()
  | _ -> Alcotest.fail "snapshot-only block stop overtook its deferred content"

let test_snapshot_discards_only_the_old_channel_owner () =
  with_exact_secret ~keeper_name:"snapshot-discard-owner" "held-secret-prefix-02"
  @@ fun redaction ->
  let stream = Stream_text.create redaction in
  ignore (feed stream
    [text_delta 0 "held-secret-"; text_delta 1 "held-secret-";
     delta 1 (Agent_core.Types.TextSnapshot "replacement");
     text_delta 1 " continuation\n";
     Agent_core.Types.ContentBlockStop {index=1}]);
  match Stream_text.on_event stream (Agent_core.Types.ContentBlockStop {index=0}) with
  | [Agent_core.Types.ContentBlockDelta {index=0;delta=TextDelta "held-secret-"};
     ContentBlockDelta {index=1;delta=TextSnapshot "replacement"};
     ContentBlockDelta {index=1;delta=TextDelta " continuation\n"};
     ContentBlockStop {index=1}; ContentBlockStop {index=0}] -> ()
  | _ -> Alcotest.fail "discarded snapshot owner consumed or restored another owner's content"

let test_long_later_content_waits_without_loss () =
  with_exact_secret ~keeper_name:"long-deferred-content" "first-secret-prefix-03"
  @@ fun redaction ->
  let stream = Stream_text.create redaction in
  ignore (Stream_text.on_event stream (text_delta 0 "first-secret-"));
  (* A workload, not a product capacity or a timing threshold. Attribution
     must not revisit these completed chunks while the first channel waits. *)
  let lines = List.init 2_000 (fun i -> string_of_int i ^ "\n") in
  List.iter (fun line ->
    Alcotest.(check int) "later lines stay in their source positions" 0
      (List.length (without_headers (Stream_text.on_event stream (text_delta 1 line))))) lines;
  let released = Stream_text.on_event stream (Agent_core.Types.ContentBlockStop {index=0}) in
  Alcotest.(check string) "all deferred lines follow the earlier text exactly once"
    ("first-secret-" ^ String.concat "" lines) (forwarded_text released)

let test_thinking_snapshot_keeps_split_secret_private () =
  with_exact_secret ~keeper_name:"thinking-snapshot" "snapshot-secret-7788" @@ fun redaction ->
  let events=feed(Stream_text.create redaction)
    [delta 0(Agent_core.Types.ThinkingDelta "condensed summary\n")
    ;delta 0(Agent_core.Types.ThinkingSnapshot "replacement snapshot-")
    ;delta 0(Agent_core.Types.ThinkingDelta "secret-7788 complete\n")
    ;Agent_core.Types.MessageStop] in
  let final=List.fold_left(fun text->function
    | Agent_core.Types.ContentBlockDelta{delta=ThinkingSnapshot value;_}->value
    | ContentBlockDelta{delta=ThinkingDelta value;_}->text^value
    | _->text) "" events in
  Alcotest.(check string) "replacement supersedes summary and redacts across its boundary"
    "replacement [REDACTED] complete\n" final;
  List.iter(function
    | Agent_core.Types.ContentBlockDelta{delta=ThinkingSnapshot text|ThinkingDelta text;_}->
      not_contains "no public event leaks secret" text "snapshot-secret-7788"
    | _->())events

(* Token_incremental streaming tests: immediate release for safe prose,
   exhaustive every-byte-offset security and exact equivalence with
   [redact_text], false-positive guards, and UTF-8 completeness. *)
let with_exact_secrets ~keeper_name secrets f =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name in
  List.iteri
    (fun idx secret ->
       write_file
         (Filename.concat (Filename.concat root "env") (Printf.sprintf "SECRET_%d" idx))
         (secret ^ "\n"))
    secrets;
  f (R.snapshot ~base_path:base ~keeper_name)

let check_incremental_exhaustive ~label ~redaction ~forbidden_substrings input =
  let expected = R.redact_text redaction input in
  let len = String.length input in
  let run_chunks chunks =
    let state = R.create_stream_state ~mode:R.Token_incremental redaction in
    let emitted = List.map (R.redact_stream_chunk state) chunks in
    let tail = R.redact_stream_finish state in
    let all_pieces = emitted @ [ tail ] in
    let joined = String.concat "" all_pieces in
    Alcotest.(check string) (label ^ ": matches redact_text") expected joined;
    List.iter
      (fun forbidden ->
         not_contains (label ^ ": joined never leaks " ^ forbidden) joined forbidden;
         List.iter
           (fun piece ->
              not_contains (label ^ ": chunk never leaks " ^ forbidden) piece forbidden)
           all_pieces)
      forbidden_substrings
  in
  (* 1-byte-at-a-time split *)
  let byte_chunks = List.init len (fun i -> String.make 1 input.[i]) in
  run_chunks byte_chunks;
  (* Every 2-chunk split at offset 1..len-1 *)
  for cut = 1 to len - 1 do
    run_chunks [ String.sub input 0 cut; String.sub input cut (len - cut) ]
  done

let test_token_incremental_releases_prose_immediately () =
  let korean_chunks = [ "안녕하세요"; ", "; "실시간 "; "스트리밍"; "입니다." ] in
  let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
  List.iter
    (fun chunk ->
       let out = R.redact_stream_chunk state chunk in
       Alcotest.(check string) ("Korean chunk released immediately: " ^ chunk) chunk out)
    korean_chunks;
  Alcotest.(check string) "nothing left at finish" "" (R.redact_stream_finish state);
  let english_chunks = [ "Hello"; ", "; "world"; "! "; "Streaming works." ] in
  let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
  List.iter
    (fun chunk ->
       let out = R.redact_stream_chunk state chunk in
       Alcotest.(check string) ("English chunk released immediately: " ^ chunk) chunk out)
    english_chunks;
  Alcotest.(check string) "nothing left at finish" "" (R.redact_stream_finish state);
  (* Keeper_stream_text_redaction forwards TextDelta and ThinkingDelta immediately without newline. *)
  let stream = Stream_text.create R.empty in
  let text_ev = Stream_text.on_event stream (text_delta 0 "토큰 단위 응답") in
  Alcotest.(check string) "TextDelta streams immediately without newline"
    "토큰 단위 응답" (forwarded_text text_ev);
  let think_ev = Stream_text.on_event stream (delta 1 (Agent_core.Types.ThinkingDelta "단계별 생각 중")) in
  Alcotest.(check string) "ThinkingDelta streams immediately without newline"
    "단계별 생각 중" (forwarded_thinking think_ev)

let test_token_incremental_exhaustive_exact_secrets () =
  let secret = "exact-stream-secret-4242" in
  with_exact_secrets ~keeper_name:"inc-exact" [ secret ] @@ fun redaction ->
  check_incremental_exhaustive
    ~label:"exact secret"
    ~redaction
    ~forbidden_substrings:[ secret; "stream-secret-4242" ]
    ("prefix " ^ secret ^ " suffix");
  with_exact_secrets ~keeper_name:"inc-json-escaped" [ quoted_secret ] @@ fun redaction ->
  check_incremental_exhaustive
    ~label:"JSON-escaped exact secret"
    ~redaction
    ~forbidden_substrings:[ quoted_secret_in_json; "quoted-value" ]
    ({|{"cmd":"echo |} ^ quoted_secret_in_json ^ {|"}|});
  let short_secret = "overlap-secret" in
  let long_secret = "overlap-secret-extended-99" in
  with_exact_secrets ~keeper_name:"inc-overlap" [ short_secret; long_secret ] @@ fun redaction ->
  check_incremental_exhaustive
    ~label:"overlapping short+long exact secrets"
    ~redaction
    ~forbidden_substrings:[ short_secret; long_secret; "extended-99" ]
    ("a " ^ long_secret ^ " b " ^ short_secret ^ " c");
  (* Cross-overlapping equal-length exact secrets *)
  let s1 = "zbcdef12" and s2 = "ef12aaaa" in
  with_exact_secrets ~keeper_name:"inc-cross-overlap" [ s1; s2 ] @@ fun redaction ->
  check_incremental_exhaustive
    ~label:"cross-overlapping exact secrets"
    ~redaction
    ~forbidden_substrings:[ s1 ]
    ("pre " ^ "zbcdef12aaaa" ^ " post");
  (* Exact secret immediately followed by structural secret *)
  let exact = "secret-val" in
  with_exact_secrets ~keeper_name:"inc-exact-then-sk" [ exact ] @@ fun redaction ->
  check_incremental_exhaustive
    ~label:"exact secret adjacent to sk- token"
    ~redaction
    ~forbidden_substrings:[ exact; "secret1234" ]
    (exact ^ "sk-" ^ "secret1234 done");
  (* Overlapping exact secrets inside sk- token *)
  with_exact_secrets ~keeper_name:"inc-sk-overlap-exact" [ "12345678"; "23456789" ] @@ fun redaction ->
  check_incremental_exhaustive
    ~label:"overlapping exact secrets inside sk- token"
    ~redaction
    ~forbidden_substrings:[ "12345678"; "23456789" ]
    ("sk-" ^ "123456789 done");
  (* Multi-line exact secret with short middle line *)
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name:"inc-multiline" in
  let multiline = "first-line-secret\nshort\nlast-line-secret" in
  write_file (Filename.concat (Filename.concat root "files") "multi") multiline;
  let redaction = R.snapshot ~base_path:base ~keeper_name:"inc-multiline" in
  check_incremental_exhaustive
    ~label:"multiline exact secret"
    ~redaction
    ~forbidden_substrings:[ "first-line-secret"; "short"; "last-line-secret" ]
    ("before\n" ^ multiline ^ "\nafter")

let test_token_incremental_exhaustive_structural_patterns () =
  let cases =
    [ "sk-proj token", "use " ^ "sk-" ^ "proj-secret1234 now", [ "proj-secret1234" ]
    ; "sk- token with _", "use " ^ "sk-" ^ "ant-api03-ab_cd-secret1234 now", [ "secret1234" ]
    ; "stripe live", "key=" ^ "sk_" ^ "live_secret1234!", [ "live_secret1234" ]
    ; "stripe test", "key=" ^ "sk_" ^ "test_secret1234!", [ "test_secret1234" ]
    ; "stripe restricted", "key=" ^ "rk_" ^ "live_secret1234!", [ "live_secret1234" ]
    ; "github ghp_", "tok=" ^ "ghp_" ^ "1234567890abcdef end", [ "1234567890abcdef" ]
    ; "github fine-grained", "tok=" ^ "github_" ^ "pat_abc.def-123 end", [ "pat_abc.def-123" ]
    ; "github stateless ghs_", "tok=" ^ "ghs_" ^ "1234.eyJ.sig end", [ "1234.eyJ.sig" ]
    ; "slack xoxb-", "tok=" ^ "xoxb-" ^ "123-456 end", [ "123-456" ]
    ; "slack xoxp-", "tok=" ^ "xoxp-" ^ "789-abc end", [ "789-abc" ]
    ; "masc mpat_", "tok=" ^ "mpat_" ^ "id1.deadbeef1234 end", [ "deadbeef1234" ]
    ; "masc msvc_", "tok=" ^ "msvc_" ^ "svc1.cafebabe5678 end", [ "cafebabe5678" ]
    ; "aws AKIA", "id=" ^ "AKIA" ^ "1234567890123456 ok", [ "1234567890123456" ]
    ; "aws ASIA", "id=" ^ "ASIA" ^ "1234567890123456 ok", [ "1234567890123456" ]
    ; "aws AKIA between Korean characters", "통" ^ "AKIA" ^ "1234567890123456은 ok", [ "1234567890123456" ]
    ; "url credential", "go https://user:pass" ^ "@example.com/path", [ "user:pass" ]
    ; "url credential with @ and :", "go https://user:p@ss:word" ^ "@example.com/path", [ "p@ss:word" ]
    ; "Authorization header", "Authorization: Bearer supersecret123\nnext", [ "supersecret123" ]
    ; "Bearer in a sentence", "run with Bearer abcdef123 now", [ "abcdef123" ]
    ; "Bearer with a padded token", "bearer\tab~c/d+1.e==, next", [ "ab~c/d+1.e==" ]
    ; "Api-Key header", "Api-Key: secret998\nnext", [ "secret998" ]
    ; "Proxy-Authorization header", "Proxy-Authorization: Basic dXNlcjpwYXNz\nnext", [ "dXNlcjpwYXNz" ]
    ; "X-Api-Key header", "X-Api-Key: secret999\nnext", [ "secret999" ]
    ; "X-Goog-Api-Key header", "X-Goog-Api-Key: googsecret888\nnext", [ "googsecret888" ]
    ; "X-Auth-Token header", "X-Auth-Token: authtok777\nnext", [ "authtok777" ]
    ; "Cookie header", "Cookie: session=opaque666\nnext", [ "opaque666" ]
    ; "Set-Cookie header", "Set-Cookie: session=opaque555; HttpOnly\nnext", [ "opaque555" ]
    ; "PEM private key block"
    , "before\n-----BEGIN " ^ "PRIVATE KEY-----\nMIIEsecretbody\n-----END " ^ "PRIVATE KEY-----\nafter"
    , [ "MIIEsecretbody" ]
    ; "PEM inside Authorization header"
    , "Authorization: x -----BEGIN " ^ "PRIVATE KEY-----\nopaque body\n-----END " ^ "PRIVATE KEY----- tail\nnext"
    , [ "opaque body"; "tail" ]
    ]
  in
  List.iter
    (fun (label, input, forbidden_substrings) ->
       check_incremental_exhaustive ~label ~redaction:R.empty ~forbidden_substrings input)
    cases

let test_token_incremental_false_positive_guards () =
  (* Word-boundary lookbehind: "ta" + "sk-1234" -> "task-1234", not redacted. *)
  let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
  let p1 = R.redact_stream_chunk state "ta" in
  let p2 = R.redact_stream_chunk state "sk-1234" in
  let p3 = R.redact_stream_finish state in
  Alcotest.(check string) "ta streams immediately" "ta" p1;
  Alcotest.(check string) "task-1234 is not falsely redacted" "task-1234" (p1 ^ p2 ^ p3);
  (* Synthetic lookbehind char must not falsely trigger 'authorization' on "ba"+"uthorization: ..." *)
  let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
  let b1 = R.redact_stream_chunk state "ba" in
  let b2 = R.redact_stream_chunk state "uthorization: keep-me\n" in
  let b3 = R.redact_stream_finish state in
  Alcotest.(check string) "bauthorization is not falsely redacted"
    "bauthorization: keep-me\n" (b1 ^ b2 ^ b3);
  (* AKIA/ASIA + 17th char must NOT be redacted. *)
  let akia17 = "AKIA" ^ "12345678901234567" in
  check_incremental_exhaustive ~label:"AKIA+17 not redacted"
    ~redaction:R.empty ~forbidden_substrings:[] akia17;
  let asia17 = "ASIA" ^ "12345678901234567" in
  check_incremental_exhaustive ~label:"ASIA+17 not redacted"
    ~redaction:R.empty ~forbidden_substrings:[] asia17;
  (* AKIA followed by exact secret vs ordinary word starting with same letter. *)
  with_exact_secrets ~keeper_name:"inc-akia-eow" [ "secret1234" ] @@ fun redaction ->
  check_incremental_exhaustive ~label:"AKIA followed by exact secret"
    ~redaction ~forbidden_substrings:[ "1234567890123456"; "secret1234" ]
    ("AKIA" ^ "1234567890123456secret1234 ");
  check_incremental_exhaustive ~label:"AKIA followed by ordinary word"
    ~redaction ~forbidden_substrings:[]
    ("AKIA" ^ "1234567890123456something ");
  (* Non-private PEM certificate and user-only SSH URL are preserved. *)
  check_incremental_exhaustive ~label:"PEM certificate preserved"
    ~redaction:R.empty ~forbidden_substrings:[]
    ("-----BEGIN CERTIFICATE-----\npublic-cert\n-----END CERTIFICATE-----\n");
  check_incremental_exhaustive ~label:"SSH user-only URL preserved"
    ~redaction:R.empty ~forbidden_substrings:[]
    "ssh://git@github.com/owner/repo.git";
  let sentence = "Send a Bearer token, or use bearer authentication." in
  check_incremental_exhaustive ~label:"a sentence that says Bearer"
    ~redaction:R.empty ~forbidden_substrings:[] sentence;
  Alcotest.(check string) "a sentence that says Bearer is preserved" sentence
    (R.redact_text R.empty sentence)

let test_token_incremental_utf8_byte_by_byte () =
  let samples = [ "가나다"; "안녕😀세상😁!"; "prefix-가나다-suffix" ] in
  List.iter
    (fun sample ->
       let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
       let chunks =
         List.init (String.length sample) (fun i ->
           let out = R.redact_stream_chunk state (String.make 1 sample.[i]) in
           Alcotest.(check bool)
             (Printf.sprintf "valid utf8 at byte %d of %S" i sample)
             true (String_util.is_valid_utf8 out);
           out)
       in
       let tail = R.redact_stream_finish state in
       Alcotest.(check bool) "valid utf8 at finish" true (String_util.is_valid_utf8 tail);
       Alcotest.(check string) "exact UTF-8 roundtrip" sample (String.concat "" chunks ^ tail))
    samples

let test_token_incremental_bounded_unterminated_pem () =
  let body = String.make 12_000 'M' in
  let input =
    "before\n-----BEGIN " ^ "PRIVATE KEY-----\n" ^ body ^ "\n-----END " ^ "PRIVATE KEY-----\nafter"
  in
  let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
  let out = R.redact_stream_chunk state input in
  let tail = R.redact_stream_finish state in
  let joined = out ^ tail in
  not_contains "oversized PEM body never leaks" joined "MMMMMM";
  contains "prefix before PEM survives" joined "before\n";
  contains "suffix after PEM survives" joined "\nafter";
  contains "PEM leaves redaction marker" joined "[REDACTED]"

(* #55006 follow-up: a structural token longer than the bounded flush window.
   The bounded flush released [0, stop) and kept the rest, so the token was
   masked up to [stop] and its body after [stop] left as copied text
   ("[REDACTED]" + 4,907 bytes of an [sk-] key 9,000 bytes long). Streaming
   must equal [redact_text] at every split, and the stream must never hold
   more than its flush threshold. *)
let check_long_token_streaming ?(mode = R.Token_incremental) ~label ~forbidden input =
  let expected = R.redact_text R.empty input in
  let len = String.length input in
  let run chunks =
    let state = R.create_stream_state ~mode R.empty in
    let fed = ref 0 in
    let outputs =
      List.map
        (fun chunk ->
           let release = R.redact_stream_chunk_mapped state chunk in
           fed := !fed + String.length chunk;
           Alcotest.(check bool)
             (Printf.sprintf "%s: pending stays bounded at byte %d" label !fed)
             true (!fed - release.consumed <= 8_192);
           Secret_patterns.render_pieces release.pieces)
        chunks
    in
    let tail = Secret_patterns.render_pieces (R.redact_stream_finish_mapped state).pieces in
    let joined = String.concat "" outputs ^ tail in
    Alcotest.(check string) (label ^ ": equals redact_text") expected joined;
    not_contains (label ^ ": no token body") joined forbidden
  in
  run [ input ];
  run (List.init len (fun i -> String.make 1 input.[i]));
  let cuts =
    [ 1; 3; 4_095; 4_096; 4_097; 4_100; 8_191; 8_192; 8_193; 8_200; 9_000; len - 1 ]
  in
  List.iter
    (fun cut ->
       if cut > 0 && cut < len then
         run [ String.sub input 0 cut; String.sub input cut (len - cut) ])
    cuts;
  let rec every step offset acc =
    if offset >= len then List.rev acc
    else every step (offset + step) (String.sub input offset (min step (len - offset)) :: acc)
  in
  run (every 4_096 0 []);
  run (every 1_000 0 [])

let test_token_incremental_long_token_crossing_bounded_flush () =
  let body = String.make 9_000 'A' in
  let forbidden = String.make 32 'A' in
  check_long_token_streaming ~label:"sk- body 9000 alone" ~forbidden ("sk-" ^ body);
  check_long_token_streaming ~label:"sk- body 9000 in prose" ~forbidden
    ("lead text " ^ "sk-" ^ body ^ " tail text");
  check_long_token_streaming ~label:"sk- body after 5000 bytes of prose" ~forbidden
    (String.make 5_000 'x' ^ " sk-" ^ body ^ " done");
  check_long_token_streaming ~label:"stripe live" ~forbidden
    ("key=" ^ "sk_" ^ "live_" ^ body ^ "!");
  check_long_token_streaming ~label:"slack xoxb-" ~forbidden
    ("tok=" ^ "xoxb-" ^ body ^ " end");
  check_long_token_streaming ~label:"github ghp_" ~forbidden
    ("tok=" ^ "ghp_" ^ body ^ " end");
  check_long_token_streaming ~label:"masc mpat_" ~forbidden
    ("tok=" ^ "mpat_" ^ "id1." ^ body ^ " end");
  check_long_token_streaming ~label:"Authorization header" ~forbidden
    ("Authorization: Bearer " ^ body ^ "\nnext line");
  check_long_token_streaming ~label:"Bearer in a sentence" ~forbidden
    ("run with Bearer 1" ^ body ^ " now");
  check_long_token_streaming ~label:"url credential with long password" ~forbidden
    ("go https://user:" ^ body ^ "@example.com/path rest");
  check_long_token_streaming ~label:"url credential with long user" ~forbidden
    ("go https://" ^ body ^ ":pw" ^ "@example.com/path rest")

(* task-4126: the line-buffered stream (shell and Execute output rows) has the
   same bounded flush. A record longer than its flush window without a newline
   must not release a structural token's body after the cut either. *)
let test_line_buffered_long_token_crossing_bounded_flush () =
  let mode = R.Line_buffered in
  let body = String.make 9_000 'A' in
  let forbidden = String.make 32 'A' in
  check_long_token_streaming ~mode ~label:"line: sk- body 9000 alone" ~forbidden ("sk-" ^ body);
  check_long_token_streaming ~mode ~label:"line: sk- body 9000 in prose" ~forbidden
    ("lead text " ^ "sk-" ^ body ^ " tail text");
  check_long_token_streaming ~mode ~label:"line: sk- body after 5000 bytes of prose" ~forbidden
    (String.make 5_000 'x' ^ " sk-" ^ body ^ " done");
  check_long_token_streaming ~mode ~label:"line: stripe live" ~forbidden
    ("key=" ^ "sk_" ^ "live_" ^ body ^ "!");
  check_long_token_streaming ~mode ~label:"line: github ghp_" ~forbidden
    ("tok=" ^ "ghp_" ^ body ^ " end");
  check_long_token_streaming ~mode ~label:"line: Authorization header" ~forbidden
    ("Authorization: Bearer " ^ body ^ "\nnext line");
  check_long_token_streaming ~mode ~label:"line: url credential with long password" ~forbidden
    ("go https://user:" ^ body ^ "@example.com/path rest")

let test_copy_for_current_domain_reuses_per_domain_without_cross_domain_sharing () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "copy-memo-keeper" in
  let root = secret_root_default ~base ~keeper_name in
  let env_file = Filename.concat (Filename.concat root "env") "SERVICE_TOKEN" in
  let secret_v1 = "secret.copy.memo.v1" in
  let secret_v2 = "secret.copy.memo.v2" in
  write_file env_file (secret_v1 ^ "\n");
  let src = R.snapshot ~base_path:base ~keeper_name in
  let copy1 = R.copy_for_current_domain src in
  let copy2 = R.copy_for_current_domain src in
  Alcotest.(check bool) "copy never shares compiled patterns with source snapshot" false
    (R.For_testing.shares_compiled_patterns src copy1);
  Alcotest.(check bool) "repeated copies on the same domain reuse compiled patterns" true
    (R.For_testing.shares_compiled_patterns copy1 copy2);
  Alcotest.(check bool) "copy keeps identical policy" true (R.same_policy src copy1);
  not_contains "copy masks v1 secret" (R.redact_text copy1 ("tok=" ^ secret_v1)) secret_v1;
  let worker =
    Domain.spawn (fun () ->
      let w1 = R.copy_for_current_domain src in
      let w2 = R.copy_for_current_domain src in
      let shares_within_worker = R.For_testing.shares_compiled_patterns w1 w2 in
      let shares_with_source = R.For_testing.shares_compiled_patterns src w1 in
      let shares_with_main_copy = R.For_testing.shares_compiled_patterns copy1 w1 in
      let masked = R.redact_text w2 ("worker=" ^ secret_v1) in
      shares_within_worker, shares_with_source, shares_with_main_copy, masked)
  in
  let shares_within_worker, shares_with_source, shares_with_main_copy, masked =
    Domain.join worker
  in
  Alcotest.(check bool) "worker domain reuses its own compiled patterns across calls" true
    shares_within_worker;
  Alcotest.(check bool) "worker domain never shares patterns with source domain" false
    shares_with_source;
  Alcotest.(check bool) "worker domain never shares patterns with main domain copy cache" false
    shares_with_main_copy;
  not_contains "worker copy masks v1 secret" masked secret_v1;
  (* Rotating the secret compiles a distinct entry without reusing stale patterns. *)
  write_file env_file (secret_v2 ^ "\n");
  let src2 = R.snapshot ~base_path:base ~keeper_name in
  let copy_v2 = R.copy_for_current_domain src2 in
  Alcotest.(check bool) "rotated exact values compile fresh patterns" false
    (R.For_testing.shares_compiled_patterns copy1 copy_v2);
  not_contains "rotated copy masks v2 secret"
    (R.redact_text copy_v2 ("tok=" ^ secret_v2)) secret_v2;
  let empty_copy = R.copy_for_current_domain R.empty in
  Alcotest.(check bool) "empty snapshot copy preserves empty policy" true
    (R.same_policy R.empty empty_copy)
;;

let test_centralized_secret_pattern_classifiers () =
  List.iter
    (fun key ->
       Alcotest.(check bool) ("sensitive config key: " ^ key) true
         (Secret_patterns.is_sensitive_config_key key))
    [ "api_key"
    ; "API-KEY"
    ; "x-custom-auth"
    ; "x-goog-key"
    ; "set-cookie"
    ; "x-session"
    ; "x-session-id"
    ; "x-hmac-sha256"
    ; "webhook_sig"
    ; "pat"
    ; "github_pat"
    ; "bearer"
    ; "passkey"
    ];
  List.iter
    (fun key ->
       Alcotest.(check bool) ("non-sensitive config key: " ^ key) false
         (Secret_patterns.is_sensitive_config_key key))
    [ "primary_key"
    ; "sort_key"
    ; "public_key"
    ; "author"
    ; "authority"
    ; "max_sessions"
    ; "x-api.version"
    ; "api_key_env"
    ; "token-path"
    ; "secret_file"
    ];
  List.iter
    (fun key ->
       Alcotest.(check bool) ("credential scalar key: " ^ key) true
         (Secret_patterns.is_credential_shaped_scalar_key key))
    [ "oauth_token"
    ; "API_KEY"
    ; "ssh_key"
    ; "Session_Id"
    ; "x-signature"
    ; "client_secret"
    ; "Passphrase"
    ];
  List.iter
    (fun key ->
       Alcotest.(check bool) ("non-credential scalar key: " ^ key) false
         (Secret_patterns.is_credential_shaped_scalar_key key))
    [ "user"; "git_protocol"; "hostname"; "model" ];
  Alcotest.(check bool) "sensitive_cli_flags contains --secret" true
    (List.mem "--secret" Secret_patterns.sensitive_cli_flags);
  Alcotest.(check bool) "sensitive_cli_assignment_markers contains token=" true
    (List.mem "token=" Secret_patterns.sensitive_cli_assignment_markers);
  Alcotest.(check string) "inline uppercase TOKEN= redacts"
    "TOKEN=[REDACTED]"
    (Secret_patterns.redact_inline_secret_assignment "TOKEN=opaque");
  Alcotest.(check string) "inline :_authToken= preserves marker casing"
    "//reg/:_authToken=[REDACTED]"
    (Secret_patterns.redact_inline_secret_assignment "//reg/:_authToken=opaque");
  Alcotest.(check string) "inline AWS_ACCESS_KEY_ID= redacts"
    "AWS_ACCESS_KEY_ID=[REDACTED]"
    (Secret_patterns.redact_inline_secret_assignment "AWS_ACCESS_KEY_ID=opaque");
  Alcotest.(check string) "ordinary assignment untouched"
    "AWS_REGION=us-east-1"
    (Secret_patterns.redact_inline_secret_assignment "AWS_REGION=us-east-1");
  Alcotest.(check bool) "command flag marker detected case-insensitively" true
    (Secret_patterns.command_has_sensitive_cli_marker "deploy --Secret foo");
  Alcotest.(check bool) "command assignment marker detected case-insensitively" true
    (Secret_patterns.command_has_sensitive_cli_marker "env PASSWORD=abc run");
  Alcotest.(check bool) "benign command has no sensitive CLI marker" false
    (Secret_patterns.command_has_sensitive_cli_marker "ls -la /tmp")
;;

let () =
  Alcotest.run
    "keeper secret redaction"
    [ ("thinking replacement",[Alcotest.test_case "split secret" `Quick test_thinking_snapshot_keeps_split_secret_private]); ( "snapshot",
        [ Alcotest.test_case "redacts every Slack app file" `Quick
            test_snapshot_redacts_every_slack_app_file;
          Alcotest.test_case "a shared Slack token file left on disk is masked" `Quick
            test_snapshot_redacts_a_left_shared_slack_token_file;
          Alcotest.test_case "an approval masks a value whole" `Quick
            test_an_approval_masks_a_value_whole;
          Alcotest.test_case "an approval masks a number that is a secret" `Quick
            test_an_approval_masks_a_number;
          Alcotest.test_case "redacts env and file exact values" `Quick
            test_snapshot_redacts_env_and_file_values;
          Alcotest.test_case "masks the value projection delivers" `Quick
            test_snapshot_masks_the_value_projection_delivers;
          Alcotest.test_case "does not exact-redact short values" `Quick
            test_short_values_are_not_exact_redacted;
          Alcotest.test_case "redacts base secret values" `Quick
            test_snapshot_redacts_base_secret_values;
          Alcotest.test_case
            "redacts remote token without projecting it"
            `Quick
            test_snapshot_redacts_remote_token_without_projecting_it;
          Alcotest.test_case "redacts json while preserving shape" `Quick
            test_json_redaction_preserves_shape;
          Alcotest.test_case "reuses the snapshot until a source changes" `Quick
            test_snapshot_is_reused_until_a_source_changes;
          Alcotest.test_case "the waiting snapshot lists the files on the pool"
            `Quick test_the_waiting_snapshot_lists_the_files_on_the_pool;
          Alcotest.test_case "redacts json object keys" `Quick
            test_json_redaction_covers_object_keys;
          Alcotest.test_case "masks an exact value in printed json" `Quick
            test_exact_value_is_masked_in_printed_json;
          Alcotest.test_case "masks an exact value in a connector's table" `Quick
            test_exact_value_is_masked_in_a_connector_table;
          Alcotest.test_case "printed json keeps no short line of a value" `Quick
            test_printed_json_keeps_no_short_line_of_a_value;
          Alcotest.test_case "stream keeps back the value and not a longer spelling" `Quick
            test_stream_keeps_back_the_value_and_not_a_longer_spelling;
          Alcotest.test_case "redacts Execute stdout stderr and combined output" `Quick
            test_execute_output_redaction_uses_keeper_snapshot;
          Alcotest.test_case "masks a long Execute output on the pool" `Quick
            test_long_execute_output_is_masked_on_the_pool;
          Alcotest.test_case "redacts a secret split across chunks" `Quick
            test_stream_redaction_hides_secret_across_chunks;
          Alcotest.test_case "redacts GitHub hosts scalar from Execute output" `Quick
            test_execute_output_redacts_github_hosts_scalar;
          Alcotest.test_case "redacts a GitHub token with a comment behind it" `Quick
            test_execute_output_redacts_a_token_with_a_comment_behind_it;
          Alcotest.test_case "redacts streamed GitHub scalar across chunks" `Quick
            test_stream_redacts_github_hosts_scalar_across_chunks;
          Alcotest.test_case "identity toggle leaves credentials masked" `Quick
            test_identity_scalar_toggle_leaves_credentials_masked;
          Alcotest.test_case "credential-shaped keys always mine their scalar" `Quick
            test_credential_shaped_keys_always_mine_their_scalar;
          Alcotest.test_case "credential markers cover the common spellings"
            `Quick test_credential_markers_cover_the_common_spellings;
          Alcotest.test_case "an identity key is visible with the switch off"
            `Quick test_identity_key_is_visible_with_the_switch_off;
          Alcotest.test_case "hosts.yml mapping lines are not secret values"
            `Quick test_hosts_mapping_lines_are_not_secret_values;
          Alcotest.test_case "bounds unterminated stream buffering" `Quick
            test_stream_emits_bounded_unterminated_output;
          Alcotest.test_case "bounded flush keeps characters whole" `Quick
            test_stream_bounded_flush_keeps_characters_whole;
          Alcotest.test_case "streams carriage-return progress" `Quick
            test_stream_emits_carriage_return_progress;
          Alcotest.test_case "redacts a secret crossing a bounded flush" `Quick
            test_stream_redacts_secret_crossing_bounded_flush;
          Alcotest.test_case "redacts an escaped secret crossing a bounded flush" `Quick
            test_stream_redacts_an_escaped_secret_crossing_bounded_flush;
          Alcotest.test_case "finds each value by its first byte" `Quick
            test_stream_finds_each_value_by_its_first_byte;
          Alcotest.test_case "bounds an overlapping repeated secret" `Quick
            test_stream_bounds_overlapping_repeated_secret;
          Alcotest.test_case "stream text: exact secret split across deltas" `Quick
            test_stream_text_redacts_an_exact_secret_split_across_deltas;
          Alcotest.test_case "stream text: pattern split across deltas" `Quick
            test_stream_text_redacts_a_pattern_split_across_deltas;
          Alcotest.test_case "stream text: thinking and tool arguments" `Quick
            test_stream_text_redacts_split_thinking_and_tool_arguments;
          Alcotest.test_case "stream text: escaped secret in tool arguments" `Quick
            test_stream_text_redacts_an_escaped_secret_in_tool_arguments;
          Alcotest.test_case "stream text: Korean passes through whole" `Quick
            test_stream_text_passes_korean_through_whole;
          Alcotest.test_case "stream text: held text is released in order" `Quick
            test_stream_text_releases_held_text_in_order;
          Alcotest.test_case "stream text: released under its own scope" `Quick
            test_stream_text_releases_under_the_scope_it_arrived_in;
          Alcotest.test_case "stream text: held arguments keep their scope" `Quick
            test_held_arguments_go_out_under_the_scope_they_arrived_in;
          Alcotest.test_case "stream text: overlapping blocks retain their secrets" `Quick
            test_overlapping_content_keeps_its_own_redaction;
          Alcotest.test_case "stream text: snapshot replaces only its pending channel" `Quick
            test_argument_snapshot_replaces_only_its_pending_channel;
          Alcotest.test_case "argument snapshot masks the secrets of its command" `Quick
            test_argument_snapshot_masks_the_secrets_of_its_command;
          Alcotest.test_case "arguments in parts mask the secrets of their command" `Quick
            test_arguments_in_parts_mask_the_secrets_of_their_command;
          Alcotest.test_case "stream text: authored interleaving retains source positions" `Quick
            test_authored_content_preserves_cross_channel_positions;
          Alcotest.test_case "stream text: snapshot-only stop retains its position" `Quick
            test_snapshot_stop_follows_its_deferred_content;
          Alcotest.test_case "stream text: snapshot replacement retains new owner content" `Quick
            test_snapshot_discards_only_the_old_channel_owner;
          Alcotest.test_case "stream text: long deferred content retains its order" `Quick
            test_long_later_content_waits_without_loss;
          Alcotest.test_case "token incremental: Korean and English prose release immediately" `Quick
            test_token_incremental_releases_prose_immediately;
          Alcotest.test_case "token incremental: exhaustive exact secret splits" `Quick
            test_token_incremental_exhaustive_exact_secrets;
          Alcotest.test_case "token incremental: exhaustive structural pattern splits" `Quick
            test_token_incremental_exhaustive_structural_patterns;
          Alcotest.test_case "token incremental: false-positive guards" `Quick
            test_token_incremental_false_positive_guards;
          Alcotest.test_case "token incremental: UTF-8 byte-by-byte completeness" `Quick
            test_token_incremental_utf8_byte_by_byte;
          Alcotest.test_case "token incremental: bounded unterminated PEM block" `Quick
            test_token_incremental_bounded_unterminated_pem;
          Alcotest.test_case "token incremental: long token crossing a bounded flush" `Quick
            test_token_incremental_long_token_crossing_bounded_flush;
          Alcotest.test_case "line buffered: long token crossing a bounded flush" `Quick
            test_line_buffered_long_token_crossing_bounded_flush;
          Alcotest.test_case
            "copy_for_current_domain reuses per domain without cross-domain sharing"
            `Quick
            test_copy_for_current_domain_reuses_per_domain_without_cross_domain_sharing;
          Alcotest.test_case
            "centralized Secret_patterns key and CLI classifiers"
            `Quick
            test_centralized_secret_pattern_classifiers;
        ] )
    ]
