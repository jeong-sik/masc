module W = Workspace_core

let with_store f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  W.with_scratch_config ~fs @@ fun config ->
  f config

let sources config =
  let rows, failures = W.get_active_agent_sources_observed config in
  List.map (fun ((agent : Masc_domain.agent), _) -> agent.name) rows, failures

let test_recovered_membership () =
  with_store @@ fun config ->
  Alcotest.(check (pair (list string) (list string))) "cold store" ([], []) (sources config);
  ignore (W.init config ~agent_name:None);
  let messages = W.messages_dir config in
  W.mkdir_p messages;
  let name = "000000037_agent_request" ^ W.committed_message_suffix in
  Out_channel.with_open_text (Filename.concat messages name) (fun oc -> output_string oc "{}");
  let state = W.state_path config in
  let document =
    `Assoc [ "active_agents", `List [ `String "member"; `Assoc [ "name", `String "legacy" ] ] ]
  in
  W.write_json config state document;
  let names, failures = sources config in
  Alcotest.(check (list string)) "only recorded strings" [ "member" ] names;
  Alcotest.(check int) "one degraded source" 1 (List.length failures);
  let recovered = W.read_state config in
  Alcotest.(check int) "full state still resumes committed sequence" 37 recovered.message_seq;
  Alcotest.(check (list string)) "same membership" names recovered.active_agents;
  let _, other_failures = W.get_active_agents_observed ~known_state:recovered config in
  Alcotest.(check (list string)) "status reports its own state fault once" [] other_failures;
  Alcotest.(check bool) "readers leave damaged state untouched" true
    (W.read_json_doc config state = Ok (Some document))

let agent : Masc_domain.agent =
    { id = None; name = "retained"; agent_type = "test"; status = Listening
    ; capabilities = []; current_task = None; session_bound_at = "2026-01-01T00:00:00Z"
    ; last_seen = "2026-01-01T00:01:00Z"; meta = None }

let write_agent config file =
  let dir = W.agents_dir config in
  W.mkdir_p dir;
  W.write_json config (Filename.concat dir file) (Masc_domain.agent_to_yojson agent)

let test_dangling_state () =
  with_store @@ fun config ->
  let path = W.state_path config in
  write_agent config "retained.json";
  Unix.symlink "absent-document" path;
  Fun.protect ~finally:(fun () -> Unix.unlink path) @@ fun () ->
  let names, failures = sources config in
  Alcotest.(check bool) "uninitialized" false (W.is_initialized config);
  Alcotest.(check int) "plain reader requires initialization" 0 (List.length (W.get_active_agents config));
  Alcotest.(check (list string)) "an absent target cannot initialize a roster" [] names;
  Alcotest.(check int) "dangling state is reported" 1 (List.length failures);
  Alcotest.(check bool) "never treated as fresh" true (Result.is_error (W.read_json_doc config path))

let test_directory_failure () =
  with_store @@ fun config ->
  ignore (W.init config ~agent_name:None);
  let state = W.read_state config in
  W.write_state config { state with active_agents = ["other-source"] };
  let dir = W.agents_dir config in
  if Sys.file_exists dir then Unix.rename dir (dir ^ ".original");
  Alcotest.(check (list string)) "absent directory" [] (snd (sources config));
  Out_channel.with_open_text dir (fun oc -> output_string oc "unavailable");
  let names, failures = sources config in
  Alcotest.(check (list string)) "membership survives inventory failure" ["other-source"] names;
  Alcotest.(check int) "directory unavailable" 1 (List.length failures);
  match W.get_agents_raw config with
  | exception Sys_error _ -> ()
  | _ -> Alcotest.fail "raw inventory hid a directory error"

let test_partial_records () =
  with_store @@ fun config ->
  ignore (W.init config ~agent_name:None);
  let dir = W.agents_dir config in
  W.mkdir_p dir;
  write_agent config "retained.json";
  let dangling = Filename.concat dir "missing.json" in
  Alcotest.(check bool) "normal removal" true (W.read_agent_if_present config dangling = Ok None);
  Unix.symlink "missing-record-target" dangling;
  Fun.protect ~finally:(fun () -> Unix.unlink dangling) @@ fun () ->
  Alcotest.(check bool) "remaining link is unreadable" true
    (Result.is_error (W.read_agent_if_present config dangling));
  List.iter (fun name -> W.write_json config (Filename.concat dir name) (`Assoc []))
    [ "private-a.json"; "private-b.json" ];
  let names, failures = sources config in
  Alcotest.(check (list string)) "the healthy record still answers" [agent.name] names;
  Alcotest.(check int) "one failure per source" 1 (List.length failures);
  Alcotest.(check bool) "no file names" false
    (List.exists (fun s -> String_util.contains_substring s "private-a.json" || String_util.contains_substring s dir) failures)

let test_record_path_is_not_a_key () =
  with_store @@ fun config ->
  ignore (W.init config ~agent_name:None);
  let dir = W.agents_dir config in
  let nested = Filename.concat dir "a" in
  W.mkdir_p nested;
  write_agent config "a/b.json";
  let path = Filename.concat dir "a:b.json" in
  Unix.symlink "absent-target" path;
  Fun.protect ~finally:(fun () -> Unix.unlink path) @@ fun () ->
  Alcotest.(check bool) "a failed local read cannot turn into a different key" true
    (Result.is_error (W.read_agent_if_present config path));
  let names, failures = sources config in
  Alcotest.(check (list string)) "no nested agents" [] names;
  Alcotest.(check int) "unreadable link" 1 (List.length failures)

let () =
  Alcotest.run "Workspace roster"
    [ "state",
      [ Alcotest.test_case "membership and sequence recovery" `Quick test_recovered_membership
      ; Alcotest.test_case "missing link target" `Quick test_dangling_state
      ]
    ; "records",
      [ Alcotest.test_case "partial inventory and raw failure" `Quick test_directory_failure
      ; Alcotest.test_case "file and backend key collision" `Quick test_record_path_is_not_a_key
      ; Alcotest.test_case "unreadable and missing entries" `Quick test_partial_records
      ] ]
