(** What [masc_transition] answers when [expected_version] is not the
    backlog's version. *)

open Alcotest
module Tool_task = Masc.Task.Tool
module Workspace = Masc.Workspace

let agent = "test-agent"

let temp_dir () =
  let path = Filename.temp_file "task_version_conflict_" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path
;;

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Array.iter (fun entry -> rm_rf (Filename.concat path entry)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> rm_rf dir)
  @@ fun () ->
  let config = Workspace.default_config dir in
  ignore (Workspace.init config ~agent_name:(Some agent));
  ignore (Masc_test_deps.add_task config ~title:"guarded" ~priority:1 ~description:"");
  f config
;;

let claim config ~expected_version =
  let ctx : Tool_task.context = { config; agent_name = agent; sw = None } in
  Tool_task.handle_transition
    ~tool_name:"masc_transition"
    ~start_time:(Tool_timing.start ())
    ctx
    (`Assoc
        [ "task_id", `String "task-001"
        ; "action", `String "claim"
        ; "expected_version", `Int expected_version
        ])
;;

(* A version behind the backlog is what a caller holds after another write;
   a version ahead of it is refused the same way. *)
let test_conflict_names_both_versions () =
  with_workspace
  @@ fun config ->
  let current = (Workspace.read_backlog config).version in
  List.iter
    (fun named ->
       let refused = claim config ~expected_version:named in
       check bool "the call is refused" false (Tool_result.is_success refused);
       check bool "as a workflow rejection" true
         (Tool_result.failure_class refused = Some Tool_result.Workflow_rejection);
       let data = Tool_result.data refused in
       let open Yojson.Safe.Util in
       check string "rule" "task_backlog_version_conflict"
         (data |> member "diagnosis" |> member "rule_id" |> to_string);
       check bool "a corrected call may succeed" true
         (data |> member "recoverable" |> to_bool);
       check int "the version the call named" named
         (data |> member "expected_version" |> to_int);
       check int "the version the backlog is at" current
         (data |> member "current_version" |> to_int);
       check string "the task the call named" "task-001"
         (data |> member "task_id" |> to_string);
       check int "the backlog did not move" current (Workspace.read_backlog config).version)
    [ current - 1; current + 1 ]
;;

(* [recoverable] is a claim about the next call: the same call, naming the
   version the refusal reported, is accepted. *)
let test_call_with_reported_version_is_accepted () =
  with_workspace
  @@ fun config ->
  let current = (Workspace.read_backlog config).version in
  let refused = claim config ~expected_version:(current + 1) in
  let reported =
    Yojson.Safe.Util.(Tool_result.data refused |> member "current_version" |> to_int)
  in
  let accepted = claim config ~expected_version:reported in
  check bool "the corrected call is accepted" true (Tool_result.is_success accepted);
  check bool "the backlog moved" true ((Workspace.read_backlog config).version > current)
;;

let () =
  run
    "task version conflict response"
    [ ( "masc_transition"
      , [ test_case "conflict names both versions" `Quick test_conflict_names_both_versions
        ; test_case "call with the reported version is accepted" `Quick
            test_call_with_reported_version_is_accepted
        ] )
    ]
;;
