(** Dashboard Tests using Alcotest *)

module Lib = Masc

(** Helper to check if str contains substring *)
let contains str substr =
  try
    ignore (Str.search_forward (Str.regexp_string substr) str 0);
    true
  with Not_found -> false

let with_scratch f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Workspace_utils.with_scratch_config ~fs f

let with_workspace f =
  with_scratch @@ fun config ->
  ignore (Lib.Workspace.init config ~agent_name:(Some "test-agent"));
  f config

(* ===== Section formatting ===== *)

let test_format_section () =
  let section = Dashboard.{
    title = "Test Section";
    content = ["Item 1"; "Item 2"; "Item 3"];
    empty_msg = "(empty)";
  } in
  let output = Dashboard.format_section section in
  Alcotest.(check bool) "has content" true (String.length output > 0);
  Alcotest.(check bool) "contains Item 1" true (contains output "Item 1");
  Alcotest.(check bool) "contains Item 2" true (contains output "Item 2")




let test_generate_lock_evidence () =
  with_workspace @@ fun config ->
  let store operation =
    match operation with
    | Ok value -> value
    | Error error -> Alcotest.fail (Backend.show_error error)
  in
  let acquire key =
    let leased = store (Workspace_utils.backend_acquire_lock config ~key ~owner:"me" ~ttl_seconds:60) in
    Alcotest.(check bool) "acquired" true leased
  in
  acquire "released";
  Alcotest.(check bool) "released" true
    (store (Workspace_utils.backend_release_lock config ~key:"released" ~owner:"me"));
  acquire "jobs:running.flock";
  let write key value =
    store (Workspace_utils.backend_set config ~key:(Backend_file_key.lease key) ~value)
  in
  write "expired" {|{"owner":"old","acquired_at":0,"expires_at":1}|};
  write "malformed" "{}";
  let full = Dashboard.generate config in
  Alcotest.(check bool) "only the current lease holds the key" true
    (contains full "Locks: 1 held / 1 expired / 1 malformed")

let test_generate_roster_failure () =
  with_workspace @@ fun config ->
  let source = Workspace_hooks.runtime_agents_fn in
  let previous = Atomic.exchange source (fun _ -> failwith "private fixture details") in
  Fun.protect ~finally:(fun () -> Atomic.set source previous) @@ fun () ->
  let compact = Dashboard.generate_compact config in
  let full = Dashboard.generate config in
  Alcotest.(check bool) "compact reports partial coverage" true (contains compact "AGENTS (partial)");
  Alcotest.(check bool) "full roster failure reaches attention" true (contains full "Agent roster incomplete");
  Alcotest.(check bool) "backend exception is kept out of the display" false
    (contains full "private fixture details" || contains compact "private fixture details")

let test_generate_partial_records () =
  with_workspace @@ fun config ->
  let dir = Lib.Workspace.agents_dir config in
  Lib.Workspace.mkdir_p dir;
  Lib.Workspace.write_json config (Filename.concat dir "private-agent.json") (`Assoc []);
  let compact = Dashboard.generate_compact config in
  let full = Dashboard.generate config in
  Alcotest.(check bool) "an unreadable record makes the roster partial" true (contains compact "AGENTS (partial)");
  Alcotest.(check bool) "full warning" true (contains full "Agent roster incomplete");
  Alcotest.(check bool) "no record details" false
    (contains full "private-agent.json" || contains compact "private-agent.json")

let damage_backlog config =
  Lib.Workspace.write_json config (Lib.Workspace.backlog_path config) (`List []);
  Lib.Workspace.invalidate_backlog_cache config

let test_recovered_tasks () =
  with_workspace @@ fun config ->
  let module W = Lib.Workspace in
  ignore (Masc_test_deps.add_task config ~title:"preserved-task" ~priority:1 ~description:"recoverable");
  let version = (W.read_backlog config).version in
  damage_backlog config;
  let compact = Dashboard.generate_compact config in
  let full = Dashboard.generate config in
  let label = Printf.sprintf "recovery snapshot r%d" version in
  Alcotest.(check bool) "the compact count names the recovered revision" true
    (contains compact label && contains compact "1 pending");
  Alcotest.(check bool) "recovered tasks retain their source" true
    (contains full label && contains full "preserved-task");
  Alcotest.(check bool) "the alert survives a tight task budget" true
    (contains (Dashboard.generate config ~max_bytes:1) label);
  Alcotest.(check bool) "display does not repair the primary" true (Result.is_error (W.read_backlog_r config))

let test_unavailable_tasks () =
  with_workspace @@ fun config ->
  let module W = Lib.Workspace in
  damage_backlog config;
  W.write_json config (W.backlog_recovery_path config) (`List []);
  let compact = Dashboard.generate_compact config in
  let full = Dashboard.generate config in
  Alcotest.(check bool) "missing evidence cannot give a zero count" true
    (contains compact "tasks unavailable" && not (contains compact "0 tasks"));
  Alcotest.(check bool) "other sections survive" true
    (contains full "Tasks unavailable" && not (contains full "(no tasks)") && contains full "Locks:");
  Alcotest.(check bool) "no storage path in the warning" false
    (contains full config.base_path || contains compact config.base_path)

(* ===== Section Tests ===== *)

let test_messages_section_empty () =
  let section = Dashboard.messages_section [] in
  Alcotest.(check string) "title" "Recent Messages" section.title;
  Alcotest.(check string) "empty_msg" "(no messages)" section.empty_msg

let make_test_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          ("name", `String name);
          ("trace_id", `String ("trace-" ^ name));
        ])
  with
  | Ok meta -> meta
  | Error err -> failwith ("make_test_meta failed: " ^ err)

(* The one row the Keepers section prints for a registered Keeper. *)
let keeper_row config =
  String.split_on_char '\n' (Dashboard.generate config)
  |> List.find (fun line -> contains line "seq=")

let test_keepers_section_empty () =
  with_workspace @@ fun config ->
  Lib.Keeper_registry.For_testing.clear ();
  Alcotest.(check bool) "empty message" true
    (contains (Dashboard.generate config) "(no Keepers registered)")

let test_keepers_section_with_entry () =
  with_workspace @@ fun config ->
  let dir = config.base_path in
  Lib.Keeper_registry.For_testing.clear ();
  ignore
    (Lib.Keeper_registry.For_testing.register ~base_path:dir "alpha"
       (make_test_meta "alpha"));
  let line = keeper_row config in
  Alcotest.(check bool) "contains keeper name" true (contains line "alpha");
  Alcotest.(check bool) "contains phase" true (contains line "running");
  Lib.Keeper_registry.For_testing.clear ()

(* Every reader of the workspace gets this text, and an error quotes what the
   Keeper was doing. *)
let test_a_keepers_last_error_is_not_quoted () =
  with_workspace @@ fun config ->
  let dir = config.base_path in
  Lib.Keeper_registry.For_testing.clear ();
  Fun.protect ~finally:Lib.Keeper_registry.For_testing.clear @@ fun () ->
  ignore
    (Lib.Keeper_registry.For_testing.register ~base_path:dir "alpha"
       (make_test_meta "alpha"));
  let parts () = List.length (String.split_on_char '|' (keeper_row config)) in
  let without_error = parts () in
  Lib.Keeper_registry.set_last_error_entry ~base_path:dir ~name:"alpha"
    "quartz lantern fell";
  Alcotest.(check int) "the row says that there is one" (without_error + 1) (parts ());
  Alcotest.(check bool) "the text does not quote it" false
    (contains (Dashboard.generate config) "quartz")

(* ===== Tasks row cap ===== *)

(* In the 72 hours before 2026-11-11 08:40 KST, 80 of the 137 masc_dashboard
   calls came back as a blob preview because the text was 16,388 to 18,719
   bytes against the 16,384 byte inline ceiling. The Tasks section was 8,985
   of 17,424 bytes in a sample, one row per active task. *)
let capped_task_rows ?max_rows ~pending_more rows =
  (Dashboard_section.tasks ?max_rows ~pending_more rows).content

let test_cap_task_rows_without_a_cap () =
  let rows = [ "a"; "b"; "c" ] in
  Alcotest.(check (list string)) "no cap and no pending left out" rows
    (capped_task_rows ~pending_more:0 rows);
  Alcotest.(check (list string)) "pending tasks the pending cap left out are counted"
    [ "a"; "b"; "c"; "   ... +4 more pending" ]
    (capped_task_rows ~pending_more:4 rows);
  Alcotest.(check (list string)) "a cap above the row count changes nothing" rows
    (capped_task_rows ~max_rows:3 ~pending_more:0 rows);
  Alcotest.(check (list string)) "a negative pending count is no pending line" rows
    (capped_task_rows ~pending_more:(-2) rows)

let test_cap_task_rows_counts_what_it_cuts () =
  let rows = [ "a"; "b"; "c"; "d"; "e" ] in
  Alcotest.(check (list string)) "three rows cut, two pending tasks left out earlier"
    [ "a"; "b"; "   ... +5 more not shown" ]
    (capped_task_rows ~max_rows:2 ~pending_more:2 rows);
  Alcotest.(check (list string)) "a zero cap keeps nothing and counts everything"
    [ "   ... +5 more not shown" ]
    (capped_task_rows ~max_rows:0 ~pending_more:0 rows);
  Alcotest.(check (list string)) "a negative cap is a zero cap"
    [ "   ... +5 more not shown" ]
    (capped_task_rows ~max_rows:(-3) ~pending_more:0 rows)

let count_of text substr =
  let rec from position found =
    match Str.search_forward (Str.regexp_string substr) text position with
    | at -> from (at + String.length substr) (found + 1)
    | exception Not_found -> found
  in
  from 0 0

(* Four pending tasks with 300 character titles, and a limit 400 bytes under
   the whole text: the Tasks section gives up rows from its tail, says how many,
   and the other sections stay. A limit above the text changes nothing. *)
let test_generate_max_bytes_cuts_the_task_rows () =
  with_workspace @@ fun config ->
  for index = 1 to 4 do
    ignore
      (Masc_test_deps.add_task config
         ~title:(Printf.sprintf "long-task-%d %s" index (String.make 300 'w'))
         ~priority:3 ~description:"d")
  done;
  let full = Dashboard.generate config in
  let limit = String.length full - 400 in
  let cut = Dashboard.generate ~max_bytes:limit config in
  Alcotest.(check bool) "the text fits the limit" true (String.length cut <= limit);
  Alcotest.(check bool) "the Tasks section lists fewer tasks" true
    (count_of cut "(pending)" < count_of full "(pending)");
  Alcotest.(check bool) "it says how many rows it left out" true (contains cut "more not shown");
  Alcotest.(check bool) "the other sections stay" true
    (contains cut "Attention Required" && contains cut "Tempo:");
  let roomy = Dashboard.generate ~max_bytes:(String.length full + 1000) config in
  Alcotest.(check int) "a limit above the text keeps every task row"
    (count_of full "(pending)") (count_of roomy "(pending)");
  Alcotest.(check bool) "and adds no line about rows left out" false
    (contains roomy "more not shown")

(* ===== Test Suite ===== *)

let format_tests = [
  "format_section with content", `Quick, test_format_section;
]

let generate_tests = [
  "held, expired and malformed leases", `Quick, test_generate_lock_evidence;
  "recoverable backlog", `Quick, test_recovered_tasks;
  "unavailable backlog", `Quick, test_unavailable_tasks;
  "roster record failure", `Quick, test_generate_partial_records;
  "incomplete runtime roster", `Quick, test_generate_roster_failure;
]

let task_cap_tests = [
  "task rows without a cap", `Quick, test_cap_task_rows_without_a_cap;
  "task rows count what a cap cuts", `Quick, test_cap_task_rows_counts_what_it_cuts;
  "generate max_bytes cuts the task rows", `Quick,
  test_generate_max_bytes_cuts_the_task_rows;
]

let section_tests = [
  "messages section empty", `Quick, test_messages_section_empty;
]

let keepers_tests = [
  "keepers section empty", `Quick, test_keepers_section_empty;
  "keepers section with entry", `Quick, test_keepers_section_with_entry;
  "a Keeper's last error is not quoted", `Quick, test_a_keepers_last_error_is_not_quoted;
]

let () =
  Alcotest.run "Dashboard" [
    "Format", format_tests;
    "Generate", generate_tests;
    "Sections", section_tests;
    "Task cap", task_cap_tests;
    "Keepers", keepers_tests;
  ]
