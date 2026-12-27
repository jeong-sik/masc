(* Read tool line-window contract (agent.read_file / tool_read_file).

   Locks the fix for the live parrot loop of 2026-07-21: the Read descriptor
   translated [limit] into [max_bytes], so a model asking for 200 LINES
   received max(512, 200) = 512 BYTES with truncated=true, could never read
   past the file head, and re-issued the byte-identical Read for 200+ calls
   inside one turn. The contract now treats [offset]/[limit] as line
   coordinates, keeps [max_bytes] as the byte budget, and reports
   [next_offset] so a follow-up call can make forward progress. *)

module Workspace = Masc.Workspace
module Json = Yojson.Safe.Util
module Keeper_registry = Masc.Keeper_registry
module Keeper_sandbox = Masc.Keeper_sandbox
module Keeper_tool_filesystem_runtime = Masc.Keeper_tool_filesystem_runtime
module Keeper_tool_descriptor = Masc.Keeper_tool_descriptor

(* Only the window search tests below vary the output ceiling. Keep the
   typed outcome for cases that check what the caller learns from a read. *)
let read_execution ~turn_sandbox_factory ~config ~meta ~args =
  Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
    ~fits_ceiling:(fun _ -> true) ~turn_sandbox_factory ~config ~meta ~args
;;

let handle_read_file ~turn_sandbox_factory ~config ~meta ~args =
  (read_execution ~turn_sandbox_factory ~config ~meta ~args).raw_output
;;

let temp_dir () =
  let d = Filename.temp_file "keeper-read-window-" "" in
  Unix.unlink d;
  Unix.mkdir d 0o755;
  d
;;

let rec ensure_dir path =
  if path = "" || path = "." || path = "/"
  then ()
  else if Sys.file_exists path
  then ()
  else (
    let parent = Filename.dirname path in
    if parent <> path then ensure_dir parent;
    Unix.mkdir path 0o755)
;;

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with
  | _ -> ()
;;

let write_file path content =
  ensure_dir (Filename.dirname path);
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)
;;

let make_meta name =
  let json =
    `Assoc
      (* [sandbox_profile] left JSON meta in 5e151702c4 (TOML=config SSOT,
         JSON=runtime-only) and 28ef484a39 started rejecting fields outside
         the declared schema, so passing it killed this suite in the decoder.
         [agent_name] is omitted for the same reason the other fixtures omit
         it: Masc_test_deps derives the canonical [keeper-<name>-agent]. *)
      [ "name", `String name
      ; "trace_id", `String ("trace-" ^ name)
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error e -> Alcotest.fail e
;;

let with_eio_fs f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Process_eio.init
    ~cwd_default:Eio.Path.(fs / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect
    ~finally:(fun () ->
      Process_eio.reset_for_testing ();
      Fs_compat.clear_fs ())
    (fun () -> f ~fs ~sw ())
;;

let allow_repo ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) repo_id =
  let repo_path =
    Filename.concat
      (Keeper_sandbox.host_root_abs_of_meta ~config meta)
      (Filename.concat "repos" repo_id)
  in
  let repo : Repo_manager_types.repository =
    { id = repo_id
    ; name = repo_id
    ; url =
        Result.get_ok
          (Repo_manager_types.Git_url.of_string
             (Printf.sprintf "https://example.invalid/%s.git" repo_id))
    ; local_path = repo_path
    ; aliases = []
    ; default_branch = Repo_manager_types.Branch.main
    ; keepers = []
    ; status = Repo_manager_types.Active
    ; auto_sync = false
    ; sync_interval = Repo_manager_types.Sync_interval.zero
    ; created_at = Int64.zero
    ; updated_at = Int64.zero
    }
  in
  (match Repo_store.save_all ~base_path:config.Workspace.base_path [ repo ] with
   | Ok () -> ()
   | Error e -> Alcotest.fail ("failed to seed repository catalog: " ^ e))
;;

let setup f =
  with_eio_fs
  @@ fun ~fs ~sw () ->
  let base = temp_dir () in
  ensure_dir (Filename.concat base Common.masc_dirname);
  Fun.protect
    ~finally:(fun () -> cleanup_dir base)
    (fun () ->
       Keeper_registry.For_testing.clear ();
       let config = Workspace.default_config base in
       Masc_test_deps.write_sandbox_image_catalog ~base_path:base
         [ "base", Masc_test_deps.live_sandbox_image_tag ];

       let meta = { (make_meta "reader") with sandbox_image = Some "base" } in
       let playground = Keeper_sandbox.host_root_abs_of_meta ~config meta in
       ensure_dir playground;
       ignore (Keeper_registry.For_testing.register ~base_path:base meta.name meta);
       allow_repo ~config ~meta "masc";
       Masc_test_deps.with_publication_recovery_registry
         ~sw
         ~fs
         ~registry_root:(Workspace.masc_dir config)
       @@ fun _registry -> f ~config ~meta ~playground)
;;

let parse raw = Yojson.Safe.from_string raw

let parse_ok raw =
  parse raw |> Json.member "ok" |> Json.to_bool_option |> Option.value ~default:false
;;

let parse_string key raw = parse raw |> Json.member key |> Json.to_string_option
let parse_int key raw = parse raw |> Json.member key |> Json.to_int_option

let parse_bool key raw =
  parse raw |> Json.member key |> Json.to_bool_option |> Option.value ~default:false
;;

let numbered_lines n =
  let buffer = Buffer.create (n * 9) in
  for i = 1 to n do
    Buffer.add_string buffer (Printf.sprintf "line-%03d\n" i)
  done;
  Buffer.contents buffer
;;

let read ~config ~meta args =
  handle_read_file
    ~turn_sandbox_factory:None
    ~config
    ~meta
    ~args
;;

(* Six Read calls from one model response used to race to create the
   Keeper's container. A new turn gets a new factory, but the same guest. *)
let parallel_read_across_turns () =
  setup @@ fun ~config ~meta ~playground ->
  let module Docker = Masc.Keeper_sandbox_runtime in
  let module Factory = Masc.Keeper_sandbox_factory in
  let inventory () =
    let timeout_sec = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read () in
    match Docker.list_containers ~base_path:config.Workspace.base_path ~keeper_name:meta.name
            ~container_kind:Docker.persistent_container_kind ~timeout_sec () with
    | Ok rows -> rows
    | Error detail -> Alcotest.fail detail
  in
  let batch_width = 6 in
  let mounted path = Filename.concat (Keeper_sandbox.container_root meta.name) path in
  let turn version =
    Eio.Switch.run @@ fun sw ->
    let factory = Factory.create ~config ~meta () in
    Eio.Switch.on_release sw (fun () -> Factory.cleanup factory);
    let read path =
      let args = Keeper_tool_descriptor.translate_input ~public:"Read"
        (`Assoc ["file_path", `String path]) in
      read_execution ~turn_sandbox_factory:(Some factory) ~config ~meta ~args
    in
    let start, release = Eio.Promise.create () in
    let pending = List.init batch_width (fun i ->
      let path = Printf.sprintf "repos/masc/document-%d.txt" i in
      let content = Printf.sprintf "%s file %d\n" version i in
      write_file (Filename.concat playground path) content;
      let job = Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Promise.await start;
        read path) in
      path, content, job)
    in
    Eio.Promise.resolve release ();
    List.iter (fun (path, expected, job) ->
      let execution = Eio.Promise.await_exn job in
      let raw = execution.Masc.Keeper_tool_execution.raw_output in
      (match execution.disposition with
       | Tool_result.Completed () -> ()
       | Tool_result.Failed _ | Tool_result.Deferred () ->
           Alcotest.failf "%s read did not complete for %s: %s" version path raw);
      if not (parse_ok raw) then Alcotest.failf "%s %s: %s" version path raw;
      Alcotest.(check (option string)) path (Some expected) (parse_string "content" raw);
      Alcotest.(check (option string)) "mounted path" (Some (mounted path)) (parse_string "path" raw))
      pending;
    let absent = "repos/masc/absent.txt" in
    let refused = read absent in
    (match refused.disposition with
     | Tool_result.Failed Tool_result.Policy_rejection -> ()
     | Tool_result.Failed _ | Tool_result.Completed () | Tool_result.Deferred () ->
         Alcotest.failf "%s expected a missing-file refusal: %s" version refused.raw_output);
    let failure = parse refused.raw_output in
    Alcotest.(check bool) "explicit refusal" false (failure |> Json.member "ok" |> Json.to_bool);
    Alcotest.(check string) "missing input" absent
      (failure |> Json.member "input_file_path" |> Json.to_string);
    Alcotest.(check string) "missing mounted path" (mounted absent)
      (failure |> Json.member "path" |> Json.to_string);
    Alcotest.(check bool) "no other file's content" false
      (List.mem_assoc "content" (Json.to_assoc failure));
    match inventory () with
    | [ { id; running = Some true; _ } ] when id <> "" -> id
    | rows -> Alcotest.failf "%s expected one running container, found %d" version (List.length rows)
  in
  Alcotest.(check bool) "no guest before the first batch" true (inventory () = []);
  Masc_test_deps.with_fixture_sandbox ~config ~meta (fun () ->
    let first = turn "cold" in
    let next = turn "warm" in
    Alcotest.(check string) "next turn adopted the same Docker ID" first next);
  Alcotest.(check bool) "fixture left no guest" true (inventory () = [])
;;

let test_parallel_read_across_turns () =
  if not (Env_config_core.real_docker_allowed_under_test ()) then Alcotest.skip ();
  parallel_read_across_turns ()
;;

(* Repeat the reported workload. Each trial gets its own workspace and a
   separate verdict so a failing start cannot hide the later ones. *)
let run_docker_read_series program =
  if not (Env_config_core.real_docker_allowed_under_test ())
     || Option.is_some (Env_config_core.fake_docker_path_opt ()) then
    failwith "The cold read series requires the live Docker test fixture";
  let starts = 20 in
  let trials =
    List.init starts (fun i ->
      let name = Printf.sprintf "fresh guest %d, six cold and six next-turn Reads" (i + 1) in
      Alcotest.test_case name `Slow parallel_read_across_turns)
  in
  let exercise_limits () =
    setup @@ fun ~config ~meta ~playground ->
    write_file (Filename.concat playground "workspace-marker") "retained";
    let other_keeper = { (make_meta "sized-reader") with sandbox_image = Some "base" } in
    ensure_dir (Keeper_sandbox.host_root_abs_of_meta ~config other_keeper);
    ignore (Keeper_registry.For_testing.register ~base_path:config.Workspace.base_path other_keeper.name other_keeper);
    Test_keeper_tool_docker_limits.run ~config ~meta ~playground ~other_keeper
  in
  Alcotest.run ~argv:[| program |] "keeper_docker_read_series"
    [ "cold-start", trials
    ; "resource limits",
      [ Alcotest.test_case "change and restore limits on persistent and manual starts"
          `Slow exercise_limits ]
    ]
;;

(* The live regression, end to end through the descriptor wire contract: a
   model sends Read {file_path, limit:200} meaning 200 lines. Before the fix
   the translation produced max_bytes=200 -> clamp 512 bytes. *)
let test_wire_limit_means_lines () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 300);
  let translated =
    Keeper_tool_descriptor.translate_input
      ~public:"Read"
      (`Assoc
          [ "file_path", `String "repos/masc/sample.ml"; "limit", `Int 200 ])
  in
  let raw = read ~config ~meta translated in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  let visible_path = Filename.concat (Keeper_sandbox.container_root meta.name) "repos/masc/sample.ml" in
  Alcotest.(check (option string)) "Read returns its path inside the Docker mount"
    (Some visible_path) (parse_string "path" raw);
  Alcotest.(check (option int)) "returned_lines" (Some 200) (parse_int "returned_lines" raw);
  Alcotest.(check (option int)) "next_offset" (Some 201) (parse_int "next_offset" raw);
  Alcotest.(check bool) "truncated" true (parse_bool "truncated" raw);
  let content = parse_string "content" raw |> Option.value ~default:"" in
  Alcotest.(check int) "content bytes exceed the old 512-byte clamp" 1800 (String.length content);
  Alcotest.(check bool)
    "starts at line 1"
    true
    (String.length content >= 9 && String.sub content 0 9 = "line-001\n")
;;

let test_read_observes_one_whole_file_while_returning_its_window () =
  setup @@ fun ~config ~meta ~playground ->
  let source_path = "repos/masc/service.toml" in
  let file = Filename.concat playground source_path in
  let fields = ["file_path", `String "service.toml"; "cwd", `String "repos/masc";
                "offset", `Int 2; "limit", `Int 1] in
  let request options =
    Keeper_tool_descriptor.translate_input ~public:"Read" (`Assoc (fields @ options))
    |> read ~config ~meta in
  let digest raw = "sha256:" ^ Agent_core_sha256.hex raw in
  let observe bytes =
    write_file file bytes;
    let raw = request ["include_source", `Bool true] in
    if not (parse_ok raw) then Alcotest.fail raw;
    Alcotest.(check (option string)) "only the requested line" (Some "region=west\r\n")
      (parse_string "content" raw);
    Alcotest.(check (option string)) "path can be passed back without cwd" (Some source_path)
      (parse_string "source_path" raw);
    Alcotest.(check (option string)) "whole file including bytes outside the window" (Some (digest bytes))
      (parse_string "source_sha256" raw) in
  observe "before\nregion=west\r\n\xff";
  observe "after\nregion=west\r\n\x00";
  List.iter (fun options ->
    let raw = request options in
    if not (parse_ok raw) then Alcotest.fail raw;
    Alcotest.(check (option string)) "ordinary reads return no file digest" None (parse_string "source_sha256" raw))
    [[]; ["include_source", `Bool false]];
  let limit = Masc.Keeper_memory_file.max_bytes in
  let prefix = "head\nregion=west\r\n" in
  let at_limit = prefix ^ String.make (limit - String.length prefix) 'a' in
  observe at_limit;
  write_file file (at_limit ^ "b");
  let oversized = request ["include_source", `Bool true] in
  Alcotest.(check bool) "no prefix is admitted as a whole-file identity" false (parse_ok oversized);
  Alcotest.(check (option string)) "oversize returns no digest" None (parse_string "source_sha256" oversized);
  let ordinary = request [] in
  if not (parse_ok ordinary) then Alcotest.fail ordinary
;;

let test_read_refuses_unavailable_or_malformed_source_observations () =
  setup @@ fun ~config ~meta ~playground ->
  let path = "repos/masc/data.txt" in
  write_file (Filename.concat playground path) "text";
  let args fields = `Assoc (("path", `String path) :: fields) in
  let keeper args = Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
    ~turn_sandbox_factory:None ~config ~meta ~args in
  let owned args = Keeper_tool_filesystem_runtime.handle_owned_read_file_with_outcome
    ~ownership_root:(Unix.realpath playground) ~args in
  let refused result =
    match result.Masc.Keeper_tool_execution.disposition with
    | Tool_result.Failed Tool_result.Policy_rejection -> ()
    | _ -> Alcotest.failf "expected source request refusal, got %s" result.raw_output in
  List.iter (fun handler ->
    refused (handler (args ["include_source", `Null]));
    refused (handler (args ["include_source", `Bool true; "include_source", `Bool false])))
    [keeper; owned];
  refused (owned (args ["include_source", `Bool true]));
  write_file (Filename.concat playground path) "\xff";
  refused (keeper (args ["include_source", `Bool true]))
;;

let test_offset_window_mid_file () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 300);
  let raw =
    read
      ~config
      ~meta
      (`Assoc
          [ "path", `String "repos/masc/sample.ml"
          ; "offset", `Int 100
          ; "limit", `Int 5
          ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  Alcotest.(check (option string))
    "window content"
    (Some "line-100\nline-101\nline-102\nline-103\nline-104\n")
    (parse_string "content" raw);
  Alcotest.(check (option int)) "next_offset" (Some 105) (parse_int "next_offset" raw)
;;

let test_tail_window_reaches_eof () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 300);
  let raw =
    read
      ~config
      ~meta
      (`Assoc [ "path", `String "repos/masc/sample.ml"; "offset", `Int 201 ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  Alcotest.(check (option int)) "returned_lines" (Some 100) (parse_int "returned_lines" raw);
  Alcotest.(check bool) "not truncated at EOF" false (parse_bool "truncated" raw);
  Alcotest.(check (option int)) "no next_offset at EOF" None (parse_int "next_offset" raw)
;;

let test_byte_budget_cuts_at_line_boundary () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 300);
  let raw =
    read
      ~config
      ~meta
      (`Assoc [ "path", `String "repos/masc/sample.ml"; "max_bytes", `Int 512 ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  let content = parse_string "content" raw |> Option.value ~default:"" in
  (* 9-byte lines: 56 lines = 504 bytes fit inside 512. *)
  Alcotest.(check int) "content is whole lines within budget" 504 (String.length content);
  Alcotest.(check bool)
    "ends on a line boundary"
    true
    (content <> "" && content.[String.length content - 1] = '\n');
  Alcotest.(check (option int)) "returned_lines" (Some 56) (parse_int "returned_lines" raw);
  Alcotest.(check (option int)) "next_offset" (Some 57) (parse_int "next_offset" raw);
  Alcotest.(check bool) "truncated" true (parse_bool "truncated" raw);
  Alcotest.(check bool) "no partial line" false (parse_bool "last_line_partial" raw)
;;

let test_single_long_line_stays_partial_but_advances () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file
    (Filename.concat playground "repos/masc/wide.txt")
    (String.make 2000 'x' ^ "\nline-2\n");
  let raw =
    read
      ~config
      ~meta
      (`Assoc [ "path", `String "repos/masc/wide.txt"; "max_bytes", `Int 512 ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  Alcotest.(check (option int)) "bytes capped" (Some 512) (parse_int "bytes" raw);
  Alcotest.(check bool) "partial line flagged" true (parse_bool "last_line_partial" raw);
  Alcotest.(check (option int))
    "next_offset advances past the partial line"
    (Some 2)
    (parse_int "next_offset" raw)
;;

let test_complete_lines_survive_scan_boundaries () =
  setup
  @@ fun ~config ~meta ~playground ->
  List.iter
    (fun (name, body, expected, truncated) ->
      write_file (Filename.concat playground ("repos/masc/" ^ name)) body;
      let raw =
        read ~config ~meta
          (`Assoc [ "path", `String ("repos/masc/" ^ name)
                  ; "max_bytes", `Int 512 ])
      in
      if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
      Alcotest.(check (option string)) name (Some expected) (parse_string "content" raw);
      Alcotest.(check bool) "complete final line is not partial" false
        (parse_bool "last_line_partial" raw);
      Alcotest.(check bool) "scan completeness is preserved" truncated
        (parse_bool "truncated" raw))
    [ "unterminated.txt", "complete at EOF", "complete at EOF", false
    ; "boundary.txt", String.make 511 'x' ^ "\nmore\n",
      String.make 511 'x' ^ "\n", true
    ]
;;

(* The verification snapshot and the judge's live read cap bytes with two
   independent literals. They agree today only because #29407 moved the
   snapshot cap from 20_000 to 200_000 while the tool ceiling already sat
   there; before that a judge could ask for ten times what the operator would
   later see in the snapshot (#27397). Nothing derives one from the other, and
   a dependency edge from lib/workspace to the tool limits does not exist, so
   pin the relation where both are visible: whatever a live read returns has
   to fit in what the snapshot records. *)
(* The behavioural case above passes whether the two caps are one value or
   two literals that happen to agree. #27397 is about the second shape: the
   doc claimed a shared reader made them inseparable while they were in fact
   independent. They now come from one place, and this says so. *)
let test_read_ceiling_and_snapshot_cap_are_one_value () =
  Alcotest.(check int)
    "the snapshot cap is the Read ceiling"
    Tool_shard_limits.read_file_max_max_bytes
    Workspace_verification_store.verification_evidence_max_bytes;
  Alcotest.(check bool)
    "and the default sits under it"
    true
    (Tool_shard_limits.read_file_default_max_bytes
     <= Tool_shard_limits.read_file_max_max_bytes)
;;

let test_live_read_cannot_outrun_the_evidence_snapshot () =
  setup
  @@ fun ~config ~meta ~playground ->
  let snapshot_cap = Workspace_verification_store.verification_evidence_max_bytes in
  (* 9 bytes a line, so this file is comfortably larger than the cap. *)
  write_file
    (Filename.concat playground "repos/masc/large.ml")
    (numbered_lines ((snapshot_cap / 9) + 5_000));
  let raw =
    read
      ~config
      ~meta
      (`Assoc
         [ "path", `String "repos/masc/large.ml"
         ; "max_bytes", `Int (snapshot_cap * 10)
         ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  let bytes = parse_int "bytes" raw |> Option.value ~default:max_int in
  Alcotest.(check bool)
    (Printf.sprintf
       "a live read of %d bytes has to fit the %d-byte snapshot cap"
       bytes
       snapshot_cap)
    true
    (bytes <= snapshot_cap);
  Alcotest.(check bool) "and the file really was larger" true (parse_bool "truncated" raw)
;;

let test_zero_limit_is_rejected () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 10);
  let raw =
    read
      ~config
      ~meta
      (`Assoc [ "path", `String "repos/masc/sample.ml"; "limit", `Int 0 ])
  in
  if parse_ok raw then Alcotest.failf "expected Read failure, got ok: %s" raw;
  let message = parse_string "error" raw |> Option.value ~default:"" in
  Alcotest.(check bool)
    "error names the limit contract"
    true
    (Astring.String.is_infix ~affix:"limit" message)
;;

let test_offset_past_eof_returns_empty () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 10);
  let raw =
    read
      ~config
      ~meta
      (`Assoc [ "path", `String "repos/masc/sample.ml"; "offset", `Int 1000 ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  Alcotest.(check (option string)) "empty content" (Some "") (parse_string "content" raw);
  Alcotest.(check (option int)) "returned_lines" (Some 0) (parse_int "returned_lines" raw);
  Alcotest.(check bool) "not truncated" false (parse_bool "truncated" raw);
  Alcotest.(check (option int)) "no next_offset" None (parse_int "next_offset" raw)
;;

(* A refused Read names whose it is to fix. A limit, path or file the caller
   named is a policy rejection, whose guidance tells the model the corrected
   call can succeed; before, these took the runtime-failure default and told
   the model its arguments were not the cause. *)
let read_failure_class ~config ~meta args =
  match
    (Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
       ~turn_sandbox_factory:None
       ~config
       ~meta
       ~args)
      .disposition
  with
  | Tool_result.Failed failure_class ->
    Some (Tool_result.tool_failure_class_to_string failure_class)
  | Tool_result.Completed () | Tool_result.Deferred () -> None
;;

let test_refusals_of_what_the_caller_named_are_policy () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 10);
  let class_of fields = read_failure_class ~config ~meta (`Assoc fields) in
  let policy = Some "policy_rejection" in
  Alcotest.(check (option string))
    "zero limit"
    policy
    (class_of [ "path", `String "repos/masc/sample.ml"; "limit", `Int 0 ]);
  Alcotest.(check (option string))
    "missing file"
    policy
    (class_of [ "path", `String "repos/masc/absent.ml" ]);
  Alcotest.(check (option string))
    "path outside the sandbox"
    policy
    (class_of [ "path", `String "/etc/passwd" ]);
  Alcotest.(check (option string)) "empty path" policy (class_of [ "path", `String "" ]);
  let execution = Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
    ~turn_sandbox_factory:None ~config ~meta
    ~args:(`Assoc [ "path", `String "repos/masc/sample.ml" ]) in
  match execution.disposition with
  | Tool_result.Completed () -> ()
  | Tool_result.Failed _ | Tool_result.Deferred () ->
    Alcotest.failf "a readable file is refused: %s" execution.raw_output
;;

let test_legacy_max_bytes_args_unchanged () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 10);
  let raw =
    read
      ~config
      ~meta
      (`Assoc [ "path", `String "repos/masc/sample.ml"; "max_bytes", `Int 4096 ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  Alcotest.(check (option string))
    "whole file"
    (Some (numbered_lines 10))
    (parse_string "content" raw);
  Alcotest.(check bool) "not truncated" false (parse_bool "truncated" raw);
  Alcotest.(check (option int)) "returned_lines" (Some 10) (parse_int "returned_lines" raw)
;;

(* The whole Read path, backend included, for a line past the first
   [read_file_max_max_bytes]: Read used to fetch that prefix and answer any
   later offset with an "offset beyond window" error. The backend now streams from the
   offset, and the runtime has to number the body it gets back from that
   offset rather than from line 1, or the window comes back empty. *)
let test_offset_past_the_old_prefix_reads_that_line () =
  setup
  @@ fun ~config ~meta ~playground ->
  let buffer = Buffer.create 400_000 in
  for i = 1 to 30_000 do
    Buffer.add_string buffer (Printf.sprintf "line-%d\n" i)
  done;
  let file = Buffer.contents buffer in
  Alcotest.(check bool)
    "the target line lies past the old prefix Read fetched"
    true
    (Astring.String.find_sub ~sub:"line-25000\n" file
     |> Option.fold ~none:false ~some:(fun at ->
       at > Tool_shard_limits.read_file_max_max_bytes));
  write_file (Filename.concat playground "repos/masc/large.ml") file;
  let raw =
    read
      ~config
      ~meta
      (`Assoc
          [ "path", `String "repos/masc/large.ml"
          ; "offset", `Int 25_000
          ; "limit", `Int 2
          ])
  in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  Alcotest.(check (option string))
    "window content"
    (Some "line-25000\nline-25001\n")
    (parse_string "content" raw);
  Alcotest.(check (option int)) "offset" (Some 25_000) (parse_int "offset" raw);
  Alcotest.(check (option int)) "next_offset" (Some 25_002) (parse_int "next_offset" raw)
;;

(* A sandbox Read streams from the window's first line, so the body it
   slices does not begin at file line 1. [first_line] carries where it does
   begin; offsets must stay file line numbers. The second case starts the
   window one line into the body, so an off-by-one in the mapping returns
   the wrong line instead of the same bytes. *)
let test_window_offsets_follow_the_body_first_line () =
  let slice = Keeper_tool_filesystem_runtime.For_testing.slice_read_window in
  let body = "line-25000\nline-25001\nline-25002\n" in
  let check_window name ~start_line ~max_lines ~expected_content ~expected_next =
    match
      slice ~start_line ~max_lines ~first_line:25_000 ~max_bytes:4096
        ~scan_complete:false body
    with
    | Error `Offset_beyond_scan ->
      Alcotest.failf "%s: window mapped past the body" name
    | Ok (content, next_offset) ->
      Alcotest.(check string) (name ^ " content") expected_content content;
      Alcotest.(check (option int)) (name ^ " next_offset") expected_next next_offset
  in
  check_window "window at the body's first line" ~start_line:25_000
    ~max_lines:(Some 2) ~expected_content:"line-25000\nline-25001\n"
    ~expected_next:(Some 25_002);
  check_window "window one line into the body" ~start_line:25_001
    ~max_lines:(Some 1) ~expected_content:"line-25001\n"
    ~expected_next:(Some 25_002)
;;

let test_schema_integer_coordinates_survive_lowering () =
  setup @@ fun ~config:_ ~meta:_ ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 5);
  List.iter (fun value ->
    let input = `Assoc
      [ "file_path", `String "repos/masc/sample.ml"; "offset", value; "limit", value ] in
    let args =
      match Masc.Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
              ~tool_name:"Read" ~input with
      | Some (Ok (_, args)) -> args
      | Some (Error error) -> Alcotest.fail (Tool_result.message error)
      | None -> Alcotest.fail "Read descriptor missing"
    in
    let execution = Keeper_tool_filesystem_runtime.handle_owned_read_file_with_outcome
      ~ownership_root:(Unix.realpath playground) ~args in
    let raw = execution.raw_output in
    if not (parse_ok raw) then Alcotest.failf "Read %s failed: %s"
      (Yojson.Safe.to_string input) raw;
    Alcotest.(check (option string)) "requested two lines from line two"
      (Some "line-002\nline-003\n") (parse_string "content" raw))
    [ `Intlit "2"; `Float 2.0 ]
;;

let test_invalid_coordinates_do_not_become_absence () =
  setup @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 5);
  let handlers =
    [ (fun args -> Keeper_tool_filesystem_runtime.handle_owned_read_file_with_outcome
        ~ownership_root:(Unix.realpath playground) ~args)
    ; (fun args -> Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
        ~turn_sandbox_factory:None ~config ~meta ~args) ] in
  List.iter (fun handle ->
  List.iter (fun field ->
    List.iter (fun value ->
      let execution = handle
        (`Assoc [ "path", `String "repos/masc/sample.ml"; field, value ]) in
      match execution.Masc.Keeper_tool_execution.disposition with
      | Tool_result.Failed failure ->
        Alcotest.(check bool) "invalid coordinate is caller policy"
          true (failure = Tool_result.Policy_rejection);
        Alcotest.(check (option string)) "no file content delivered"
          None (parse_string "content" execution.raw_output);
        let error = parse_string "error" execution.raw_output |> Option.value ~default:"" in
        Alcotest.(check bool) "error identifies the coordinate" true
          (Astring.String.is_infix ~affix:field error)
      | Tool_result.Completed () | Tool_result.Deferred () ->
        Alcotest.failf "%s=%s returned file content instead of rejecting: %s"
          field (Yojson.Safe.to_string ~std:false value) execution.raw_output)
      [ `Intlit "99999999999999999999999999999999999"
      ; `Int 0; `Int (-1); `String "2"; `String "oops"; `Null; `Float 2.5
      ; `Float infinity; `Float nan; `Float (-. (float_of_int min_int))
      ; `Bool true; `List []; `Assoc [] ])
    [ "offset"; "limit" ]) handlers
;;

let test_non_object_read_arguments_are_rejected () =
  setup @@ fun ~config ~meta ~playground ->
  let check execution =
    match execution.Masc.Keeper_tool_execution.disposition with
    | Tool_result.Failed Tool_result.Policy_rejection ->
      let error = parse_string "error" execution.raw_output |> Option.value ~default:"" in
      Alcotest.(check bool) "error names the object contract" true
        (Astring.String.is_infix ~affix:"object" error)
    | Tool_result.Failed _ | Tool_result.Completed () | Tool_result.Deferred () ->
      Alcotest.failf "non-object Read arguments were not rejected as caller policy: %s"
        execution.raw_output
  in
  Keeper_tool_filesystem_runtime.handle_owned_read_file_with_outcome
    ~ownership_root:(Unix.realpath playground) ~args:`Null |> check;
  Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
    ~turn_sandbox_factory:None ~config ~meta ~args:`Null |> check
;;

(* The page a Read returns, fitted to the ceiling of the lane that runs it.
   [serialized] renders the slice with the fields the handler puts around it,
   [next_offset] included, so the ceiling is compared with what is sent. *)
module Window = Masc.Keeper_tool_read_window

let ceiling_16k = Common.max_tool_result_wire_bytes
let ceiling_64k = Common.max_agent_core_inline_result_bytes
let read_budget = Tool_shard_limits.read_file_default_max_bytes

let serialized (slice : Window.read_window_slice) ~start_line =
  Yojson.Safe.to_string
    (`Assoc
        ([ "ok", `Bool true
         ; "path", `String "repos/masc/sample.ml"
         ; "bytes", `Int (String.length slice.window_content)
         ; "truncated", `Bool slice.window_truncated
         ; "offset", `Int start_line
         ; "returned_lines", `Int slice.returned_lines
         ; "content", `String slice.window_content
         ]
         @ (match slice.next_offset with
            | Some next -> [ "next_offset", `Int next ]
            | None -> [])
         @ (if slice.last_line_partial then [ "last_line_partial", `Bool true ] else [])
         @ [ "via", `String "sandbox" ]))
;;

let window_at ?limit start_line =
  let coordinates =
    ("offset", `Int start_line)
    :: (match limit with Some lines -> [ "limit", `Int lines ] | None -> [])
  in
  match Window.of_args (`Assoc coordinates) with
  | Ok window -> window
  | Error _ -> Alcotest.fail "a line coordinate of one or more is accepted"
;;

(* The bytes from file line [line] on, as a sandbox streams them. *)
let from_line file line =
  let rec skip index remaining =
    if remaining = 0 then index
    else (
      match String.index_from_opt file index '\n' with
      | Some nl -> skip (nl + 1) (remaining - 1)
      | None -> String.length file)
  in
  let start = skip 0 (line - 1) in
  String.sub file start (String.length file - start)
;;

(* One Read call as the handler makes it: fetch [read_budget] bytes from the
   window's first line, then cut the page to [ceiling]. [scan_complete] is
   tied to the fetch, as in the handler. *)
let read_page ~ceiling file ~start_line =
  let tail = from_line file start_line in
  let body = String.sub tail 0 (min (String.length tail) read_budget) in
  let fits slice = String.length (serialized slice ~start_line) <= ceiling in
  Window.slice_read_window_fitting ~fits ~window:(window_at start_line) ~first_line:start_line
    ~max_bytes:read_budget ~scan_complete:(String.length body < read_budget) body
;;

let unfitted_page file =
  match
    Window.slice_read_window ~window:(window_at 1) ~first_line:1 ~max_bytes:read_budget
      ~scan_complete:(String.length file < read_budget)
      (String.sub file 0 (min (String.length file) read_budget))
  with
  | Ok slice -> slice
  | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
;;

(* Pages read in order from line 1. Each must fit [ceiling]; the loop stops at
   the page that reports no [next_offset]. *)
let pages_in_order ~ceiling file =
  let rec go start_line fuel acc =
    if fuel = 0 then Alcotest.fail "paging did not reach the end of the file"
    else (
      match read_page ~ceiling file ~start_line with
      | Error `Offset_beyond_scan -> Alcotest.fail "a page start lies beyond the scan"
      | Ok slice ->
        Alcotest.(check bool) "a fitted page ends on a line break" false slice.last_line_partial;
        let acc = slice :: acc in
        (match slice.next_offset with
         | None -> List.rev acc
         | Some next ->
           Alcotest.(check bool) "the next page starts after this one" true (next > start_line);
           go next (fuel - 1) acc))
  in
  go 1 1_000 []
;;

let joined pages =
  String.concat "" (List.map (fun (slice : Window.read_window_slice) -> slice.window_content) pages)
;;

let sixty_byte_lines total =
  let line i = Printf.sprintf "%-59s\n" (Printf.sprintf "row-%05d" i) in
  let rec build i acc =
    if String.length acc >= total then acc else build (i + 1) (acc ^ line i)
  in
  build 1 ""
;;

let test_a_full_page_that_is_over_the_ceiling_is_cut_to_fit () =
  let file = sixty_byte_lines 20_000 in
  let unfitted = unfitted_page file in
  Alcotest.(check bool) "the unfitted page is over the ceiling" true
    (String.length (serialized unfitted ~start_line:1) > ceiling_16k);
  match read_page ~ceiling:ceiling_16k file ~start_line:1 with
  | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
  | Ok page ->
    Alcotest.(check bool) "the page fits" true
      (String.length (serialized page ~start_line:1) <= ceiling_16k);
    Alcotest.(check bool) "more of the file remains" true (Option.is_some page.next_offset);
    Alcotest.(check bool) "the page is shorter than the unfitted one" true
      (page.returned_lines < unfitted.returned_lines);
    (* One more line would not have fit: the page is the largest, not a stub. *)
    let one_more =
      match
        Window.slice_read_window
          ~window:(window_at ~limit:(page.returned_lines + 1) 1)
          ~first_line:1 ~max_bytes:read_budget ~scan_complete:false
          (String.sub file 0 read_budget)
      with
      | Ok slice -> slice
      | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
    in
    Alcotest.(check bool) "the next line would be over the ceiling" true
      (String.length (serialized one_more ~start_line:1) > ceiling_16k)
;;

let test_pages_read_in_order_join_back_into_the_file () =
  let file = sixty_byte_lines 50_000 in
  let pages = pages_in_order ~ceiling:ceiling_16k file in
  Alcotest.(check bool) "the file took several pages" true (List.length pages > 1);
  Alcotest.(check string) "the pages are the file" file (joined pages);
  List.iteri
    (fun i slice ->
       let start_line =
         1 + List.fold_left (fun n (p : Window.read_window_slice) -> n + p.returned_lines) 0
               (List.filteri (fun j _ -> j < i) pages)
       in
       Alcotest.(check bool) "every page fits" true
         (String.length (serialized slice ~start_line) <= ceiling_16k))
    pages
;;

let test_a_window_that_fits_is_unchanged () =
  let file = sixty_byte_lines 3_000 in
  let fitted = read_page ~ceiling:ceiling_16k file ~start_line:1 in
  let plain =
    Window.slice_read_window ~window:(window_at 1) ~first_line:1 ~max_bytes:read_budget
      ~scan_complete:(String.length file < read_budget) file
  in
  Alcotest.(check bool) "same slice as without a ceiling" true (fitted = plain);
  let limited = window_at ~limit:10 1 in
  let fits slice = String.length (serialized slice ~start_line:1) <= ceiling_16k in
  Alcotest.(check bool) "same slice for a line limit" true
    (Window.slice_read_window_fitting ~fits ~window:limited ~first_line:1 ~max_bytes:read_budget
       ~scan_complete:true file
     = Window.slice_read_window ~window:limited ~first_line:1 ~max_bytes:read_budget
         ~scan_complete:true file)
;;

let test_a_wider_ceiling_changes_nothing () =
  let file = sixty_byte_lines 20_000 in
  let wide = read_page ~ceiling:ceiling_64k file ~start_line:1 in
  Alcotest.(check bool) "the page is the one a ceiling-free read returns" true
    (match wide with
     | Ok page -> page = unfitted_page file
     | Error `Offset_beyond_scan -> false)
;;

(* JSON escaping makes the serialized page longer than its content: quotes and
   backslashes double, control characters take six bytes. *)
let test_escaped_content_still_fits () =
  let line i =
    let pattern = [| "\""; "\\"; "\001"; "\t"; "\r"; "\027" |] in
    String.concat "" (List.init 40 (fun k -> pattern.((i + k) mod Array.length pattern))) ^ "\n"
  in
  let rec build i acc =
    if String.length acc >= 40_000 then acc else build (i + 1) (acc ^ line i)
  in
  let file = build 0 "" in
  let pages = pages_in_order ~ceiling:ceiling_16k file in
  Alcotest.(check string) "the pages are the file" file (joined pages);
  List.iter
    (fun (slice : Window.read_window_slice) ->
       Alcotest.(check bool) "a page returns lines" true (slice.returned_lines > 0))
    pages;
  match read_page ~ceiling:ceiling_16k file ~start_line:1 with
  | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
  | Ok page ->
    Alcotest.(check bool) "the first page fits" true
      (String.length (serialized page ~start_line:1) <= ceiling_16k)
;;

let line_of_length length = String.make length 'a' ^ "\n"

let test_a_first_line_over_the_ceiling_is_returned_unchanged () =
  let two_byte_character = "\xc3\xa9" in
  let multibyte_line = String.concat "" (List.init 9_000 (fun _ -> two_byte_character)) ^ "\n" in
  let long_line = line_of_length 25_000 in
  List.iter
    (fun (name, file) ->
       match read_page ~ceiling:ceiling_16k file ~start_line:1 with
       | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
       | Ok page ->
         Alcotest.(check bool) (name ^ ": the page is the one a ceiling-free read returns")
           true (page = unfitted_page file))
    [ "a first line over the ceiling", multibyte_line ^ sixty_byte_lines 1_500
    ; "a first line over the byte budget", long_line ^ "tail\n"
    ]
;;

(* The longest first line whose page, holding that line alone, fits. One byte
   more and no whole line fits; one byte fewer and the line is not at the edge. *)
let test_a_first_line_at_the_ceiling_is_returned_whole () =
  let file_of length = line_of_length length ^ sixty_byte_lines 600 in
  let one_line_fits length =
    match
      Window.slice_read_window ~window:(window_at ~limit:1 1) ~first_line:1
        ~max_bytes:read_budget ~scan_complete:true (file_of length)
    with
    | Ok slice -> String.length (serialized slice ~start_line:1) <= ceiling_16k
    | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
  in
  let rec longest length =
    if length = 0 then Alcotest.fail "no first line fits the ceiling"
    else if one_line_fits length then length
    else longest (length - 1)
  in
  let edge = longest ceiling_16k in
  (match read_page ~ceiling:ceiling_16k (file_of edge) ~start_line:1 with
   | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
   | Ok page ->
     Alcotest.(check string) "the page is the first line, whole" (line_of_length edge)
       page.window_content;
     Alcotest.(check bool) "the line is not cut" false page.last_line_partial;
     Alcotest.(check (option int)) "the next page starts on the next line" (Some 2)
       page.next_offset);
  let one_more = file_of (edge + 1) in
  match read_page ~ceiling:ceiling_16k one_more ~start_line:1 with
  | Error `Offset_beyond_scan -> Alcotest.fail "line 1 lies inside the file"
  | Ok page ->
    Alcotest.(check bool) "no whole line fits, so the page is the unfitted one" true
      (page = unfitted_page one_more)
;;

(* The handler serializes the page it returns and asks the check about that
   text, so the raw result of a Read is within the ceiling it was given. *)
let test_read_result_fits_the_ceiling_it_is_given () =
  setup
  @@ fun ~config ~meta ~playground ->
  write_file (Filename.concat playground "repos/masc/sample.ml") (numbered_lines 2_500);
  let args = `Assoc [ "path", `String "repos/masc/sample.ml" ] in
  let read_with fits_ceiling =
    (Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
       ~fits_ceiling ~turn_sandbox_factory:None ~config ~meta ~args)
      .raw_output
  in
  let unbounded = read_with (fun _ -> true) in
  Alcotest.(check bool) "without a ceiling the page is over it" true
    (String.length unbounded > ceiling_16k);
  let raw = read_with (fun text -> String.length text <= ceiling_16k) in
  if not (parse_ok raw) then Alcotest.failf "expected Read ok, got: %s" raw;
  Alcotest.(check bool) "the result fits the ceiling" true (String.length raw <= ceiling_16k);
  Alcotest.(check bool) "truncated" true (parse_bool "truncated" raw);
  Alcotest.(check bool) "next_offset is set" true (Option.is_some (parse_int "next_offset" raw))
;;

let run_window_tests argv =
  Alcotest.run ~argv
    "keeper_tool_read_window"
    [ ( "read-line-window"
      , [ Alcotest.test_case "schema integer coordinates survive lowering" `Quick
            test_schema_integer_coordinates_survive_lowering
        ; Alcotest.test_case "invalid coordinates do not become absence" `Quick
            test_invalid_coordinates_do_not_become_absence
        ; Alcotest.test_case "non-object Read arguments are rejected" `Quick
            test_non_object_read_arguments_are_rejected
        ; Alcotest.test_case "wire limit means lines" `Quick test_wire_limit_means_lines
        ; Alcotest.test_case "six cold Reads and six next-turn Reads share a live Docker guest"
            `Quick test_parallel_read_across_turns
        ; Alcotest.test_case "Read can bind a line window to the whole file" `Quick
            test_read_observes_one_whole_file_while_returning_its_window
        ; Alcotest.test_case "Read refuses unavailable or malformed source requests" `Quick
            test_read_refuses_unavailable_or_malformed_source_observations
        ; Alcotest.test_case "offset window mid file" `Quick test_offset_window_mid_file
        ; Alcotest.test_case "tail window reaches EOF" `Quick test_tail_window_reaches_eof
        ; Alcotest.test_case
            "byte budget cuts at line boundary"
            `Quick
            test_byte_budget_cuts_at_line_boundary
        ; Alcotest.test_case
            "single long line stays partial but advances"
            `Quick
            test_single_long_line_stays_partial_but_advances
        ; Alcotest.test_case "complete lines survive scan boundaries" `Quick
            test_complete_lines_survive_scan_boundaries
        ; Alcotest.test_case
            "a live read cannot outrun the evidence snapshot"
            `Quick
            test_live_read_cannot_outrun_the_evidence_snapshot
        ; Alcotest.test_case
            "read ceiling and snapshot cap are one value"
            `Quick
            test_read_ceiling_and_snapshot_cap_are_one_value
        ; Alcotest.test_case "zero limit is rejected" `Quick test_zero_limit_is_rejected
        ; Alcotest.test_case
            "offset past EOF returns empty"
            `Quick
            test_offset_past_eof_returns_empty
        ; Alcotest.test_case
            "legacy max_bytes args unchanged"
            `Quick
            test_legacy_max_bytes_args_unchanged
        ; Alcotest.test_case
            "offset past the old prefix reads that line"
            `Quick
            test_offset_past_the_old_prefix_reads_that_line
        ; Alcotest.test_case
            "window offsets follow the body's first line"
            `Quick
            test_window_offsets_follow_the_body_first_line
        ; Alcotest.test_case
            "refusals of what the caller named are policy"
            `Quick
            test_refusals_of_what_the_caller_named_are_policy
        ; Alcotest.test_case
            "a full page over the ceiling is cut to fit"
            `Quick
            test_a_full_page_that_is_over_the_ceiling_is_cut_to_fit
        ; Alcotest.test_case
            "pages read in order join back into the file"
            `Quick
            test_pages_read_in_order_join_back_into_the_file
        ; Alcotest.test_case
            "a window that fits is unchanged"
            `Quick
            test_a_window_that_fits_is_unchanged
        ; Alcotest.test_case
            "a wider ceiling changes nothing"
            `Quick
            test_a_wider_ceiling_changes_nothing
        ; Alcotest.test_case
            "escaped content still fits"
            `Quick
            test_escaped_content_still_fits
        ; Alcotest.test_case
            "a first line over the ceiling is returned unchanged"
            `Quick
            test_a_first_line_over_the_ceiling_is_returned_unchanged
        ; Alcotest.test_case
            "a first line at the ceiling is returned whole"
            `Quick
            test_a_first_line_at_the_ceiling_is_returned_whole
        ; Alcotest.test_case
            "a Read result fits the ceiling it is given"
            `Quick
            test_read_result_fits_the_ceiling_it_is_given
        ] )
    ]
;;

let () =
  match Sys.argv with
  | [| program; "--docker-read-series" |] -> run_docker_read_series program
  | argv -> run_window_tests argv
;;
