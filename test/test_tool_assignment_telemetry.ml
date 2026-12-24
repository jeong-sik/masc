(** Tests for Tool_assignment_telemetry.

    Covers: the rows written for Assigned, Called and Completed, their linkage
    by assignment id, and the store following the base path. *)

open Alcotest
open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_tool_assignment_telemetry_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else
        Unix.unlink path
  in
  try rm dir with _ -> ()

let with_eio_temp_base_path f =
  let dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      Masc_test_deps.with_workspace dir @@ fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      f ())

(* The rows of the store under the base path in force, oldest first. *)
let written_rows () =
  let location =
    Dated_jsonl.Store.(at (root_of_base_path ~base_path:(Env_config.base_path ())) Root.Tool_events)
  in
  Dated_jsonl.read_recent (Dated_jsonl.open_store location) 50

let text key row = Yojson.Safe.Util.(row |> member key |> to_string)

let event_types rows = List.map (text "event_type") rows

(* The store answers for the base path in force. A test executable moves
   between workspaces and deletes the ones it leaves; a store bound to the
   first one wrote into a deleted directory, which #34341 turned from a silent
   write into a reopen failure (three production Codex tests, 2026-09-08). *)
let test_store_follows_the_base_path () =
  with_eio_temp_base_path (fun () ->
    Tool_assignment_telemetry.reset_for_testing ();
    let first = Env_config.base_path () in
    let (_ : string) =
      Tool_assignment_telemetry.emit_assigned
        ~agent_id:"agent-move"
        ~profile:"keeper"
        ~tool_list:[ "bash" ]
        ~reason:"first workspace"
        ()
    in
    let second = temp_dir () in
    Fun.protect
      ~finally:(fun () -> cleanup_dir second)
      (fun () ->
        cleanup_dir first;
        Masc_test_deps.with_workspace second @@ fun () ->
        let assignment_id =
          Tool_assignment_telemetry.emit_assigned
            ~agent_id:"agent-move"
            ~profile:"keeper"
            ~tool_list:[ "read" ]
            ~reason:"second workspace"
            ()
        in
        check bool "the second workspace holds the store under .masc" true
          (Sys.file_exists (Filename.concat second ".masc/tool-events"));
        check bool "nothing is written beside .masc" false
          (Sys.file_exists (Filename.concat second "data"));
        (match Tool_assignment_telemetry.find_latest_assignment_id ~agent_id:"agent-move" with
         | Some id -> check string "index restarted with the new workspace" assignment_id id
         | None -> fail "the new workspace's assignment is not indexed");
        match written_rows () with
        | [ row ] ->
          check string "the row is an assignment" "Assigned" (text "event_type" row);
          check string "the row is the second workspace's" assignment_id (text "assignment_id" row);
          check string "reason" "second workspace" (text "reason" row)
        | rows -> fail (Printf.sprintf "expected one row, got %d" (List.length rows))))

(* --- Test 1: Assigned snapshot has all fields --- *)

let test_assigned_snapshot_has_all_fields () =
  with_eio_temp_base_path (fun () ->
    Tool_assignment_telemetry.reset_for_testing ();
    let assignment_id =
      Tool_assignment_telemetry.emit_assigned
        ~agent_id:"agent-1"
        ~profile:"keeper"
        ~tool_list:[ "bash"; "read" ]
        ~reason:"test assignment"
        ()
    in
    check bool "assignment_id non-empty" true (String.length assignment_id > 0);
    check (option string) "the index holds the assignment" (Some assignment_id)
      (Tool_assignment_telemetry.find_latest_assignment_id ~agent_id:"agent-1");
    match written_rows () with
    | [ row ] ->
      check string "event_type" "Assigned" (text "event_type" row);
      check string "assignment_id" assignment_id (text "assignment_id" row);
      check string "agent_id" "agent-1" (text "agent_id" row);
      check string "profile" "keeper" (text "profile" row);
      check string "reason" "test assignment" (text "reason" row);
      check (list string) "tool_list" [ "bash"; "read" ]
        Yojson.Safe.Util.(row |> member "tool_list" |> to_list |> List.map to_string)
    | rows -> fail (Printf.sprintf "expected one row, got %d" (List.length rows)))

(* --- Test 2: Called links to correct assignment_id --- *)

let test_called_links_to_assignment_id () =
  with_eio_temp_base_path (fun () ->
    Tool_assignment_telemetry.reset_for_testing ();
    let assignment_id =
      Tool_assignment_telemetry.emit_assigned
        ~agent_id:"agent-2"
        ~profile:"Full"
        ~tool_list:[ "bash" ]
        ()
    in
    let called_id =
      Tool_assignment_telemetry.emit_called
        ~agent_id:"agent-2"
        ~tool_name:"bash"
        ~source:"test"
        ()
    in
    check (option string) "called links to assigned" (Some assignment_id) called_id;
    match written_rows () with
    | [ assigned; called ] ->
      check (list string) "rows" [ "Assigned"; "Called" ] (event_types [ assigned; called ]);
      check string "the call names its assignment" assignment_id (text "assignment_id" called);
      check string "tool_name" "bash" (text "tool_name" called);
      check string "source" "test" (text "source" called)
    | rows -> fail (Printf.sprintf "expected two rows, got %d" (List.length rows)))

(* --- Test 3: The rows keep the order of the call --- *)

let test_completed_follows_its_call () =
  with_eio_temp_base_path (fun () ->
    Tool_assignment_telemetry.reset_for_testing ();
    let assignment_id =
      Tool_assignment_telemetry.emit_assigned
        ~agent_id:"agent-3"
        ~profile:"Managed_agent"
        ~tool_list:[ "read" ]
        ()
    in
    check (option string) "called assignment_id" (Some assignment_id)
      (Tool_assignment_telemetry.emit_called
         ~agent_id:"agent-3"
         ~tool_name:"read"
         ~source:"test"
         ());
    Tool_assignment_telemetry.emit_completed
      ~assignment_id
      ~tool_name:"read"
      ~success:true
      ~duration_ms:42.0
      ();
    let rows = written_rows () in
    check (list string) "rows are written in order" [ "Assigned"; "Called"; "Completed" ]
      (event_types rows);
    check (list string) "every row names the assignment"
      [ assignment_id; assignment_id; assignment_id ]
      (List.map (text "assignment_id") rows);
    match List.rev rows with
    | completed :: _ ->
      let open Yojson.Safe.Util in
      check bool "success" true (completed |> member "success" |> to_bool);
      check (float 0.0) "duration_ms" 42.0 (completed |> member "duration_ms" |> to_float);
      check bool "a success has no error kind" true (completed |> member "error_kind" = `Null)
    | [] -> fail "expected the completed row")

let test_completed_keeps_its_error_kind () =
  with_eio_temp_base_path (fun () ->
    Tool_assignment_telemetry.reset_for_testing ();
    let assignment_id =
      Tool_assignment_telemetry.emit_assigned
        ~agent_id:"agent-3b"
        ~profile:"Managed_agent"
        ~tool_list:[ "read" ]
        ()
    in
    Tool_assignment_telemetry.emit_completed
      ~assignment_id
      ~tool_name:"read"
      ~success:false
      ~duration_ms:7.0
      ?error_kind:(Tool_assignment_telemetry.error_kind_of_string "timeout")
      ();
    match written_rows () with
    | [ _; completed ] ->
      check string "event_type" "Completed" (text "event_type" completed);
      check string "error kind" "timeout" (text "error_kind" completed)
    | rows -> fail (Printf.sprintf "expected two rows, got %d" (List.length rows)))

(* --- Test 4: Config hash format validation --- *)

let test_config_hash_format () =
  with_eio_temp_base_path (fun () ->
    Tool_assignment_telemetry.reset_for_testing ();
    let (_ : string) =
      Tool_assignment_telemetry.emit_assigned
        ~agent_id:"agent-4"
        ~profile:"Operator_remote"
        ~tool_list:[ "bash"; "read"; "write" ]
        ()
    in
    match written_rows () with
    | [ row ] ->
      let config_hash = text "config_hash" row in
      check int "config_hash is a SHA-256 in hex" 64 (String.length config_hash);
      let is_hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') in
      check bool "config_hash all hex" true (String.for_all is_hex config_hash)
    | rows -> fail (Printf.sprintf "expected one row, got %d" (List.length rows)))

(* --- Test 5: A later assignment replaces the earlier one in the index --- *)

let test_the_latest_assignment_is_indexed () =
  with_eio_temp_base_path (fun () ->
    Tool_assignment_telemetry.reset_for_testing ();
    let assign tool_list =
      Tool_assignment_telemetry.emit_assigned
        ~agent_id:"agent-5"
        ~profile:"keeper"
        ~tool_list
        ()
    in
    let first = assign [ "bash" ] in
    let second = assign [ "read" ] in
    check (list string) "both rows are written in order" [ first; second ]
      (List.map (text "assignment_id") (written_rows ()));
    check (option string) "the index holds the later one" (Some second)
      (Tool_assignment_telemetry.find_latest_assignment_id ~agent_id:"agent-5"))

let () =
  run "Tool_assignment_telemetry"
    [
      ( "assignment lifecycle",
        [
          test_case "assigned snapshot has all fields" `Quick
            test_assigned_snapshot_has_all_fields;
          test_case "the store follows the base path" `Quick
            test_store_follows_the_base_path;
          test_case "called links to assignment_id" `Quick
            test_called_links_to_assignment_id;
          test_case "completed follows its call" `Quick
            test_completed_follows_its_call;
          test_case "completed keeps its error kind" `Quick
            test_completed_keeps_its_error_kind;
          test_case "config hash format" `Quick test_config_hash_format;
          test_case "the latest assignment is indexed" `Quick
            test_the_latest_assignment_is_indexed;
        ] );
    ]
