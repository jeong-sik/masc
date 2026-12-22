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

let test_dangling_state () =
  with_store @@ fun config ->
  let path = W.state_path config in
  Unix.symlink "absent-document" path;
  Fun.protect ~finally:(fun () -> Unix.unlink path) @@ fun () ->
  let names, failures = sources config in
  Alcotest.(check (list string)) "no invented members" [] names;
  Alcotest.(check int) "dangling state is reported" 1 (List.length failures);
  Alcotest.(check bool) "never treated as fresh" true (Result.is_error (W.read_json_doc config path))

let () =
  Alcotest.run "Workspace roster"
    [ "state",
      [ Alcotest.test_case "membership and sequence recovery" `Quick test_recovered_membership
      ; Alcotest.test_case "missing link target" `Quick test_dangling_state
      ] ]
