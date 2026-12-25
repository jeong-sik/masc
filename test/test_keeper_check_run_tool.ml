(* The group check tools a Keeper calls: start packs the named files into
   deliverable.tar and runs the group's check on the stub box of
   {!Check_box_fixture}; status and cancel are for the Keeper that started the
   run. *)

open Alcotest
open Masc
open Check_box_fixture
module Record = Keeper_check_run_record
module Service = Keeper_check_run_service
module Tool = Keeper_check_run_tool
module Deliverable = Keeper_check_deliverable
module Store = Workspace_verification_store

let deep_path = "site/" ^ String.make 110 'd' ^ "/note.txt"

let files =
  [ "site/index.html", "<h1>hi</h1>"; "site/a.css", "body{}\n"; deep_path, "deep" ]
;;

let packed files =
  match Deliverable.pack files with
  | Ok bytes -> bytes
  | Error error -> fail (Deliverable.error_to_string error)
;;

let refusal files =
  match Deliverable.pack files with
  | Ok _ -> "packed"
  | Error error -> Deliverable.error_to_string error
;;

let test_the_same_files_make_the_same_archive () =
  check string "the order the files are named in does not matter" (packed files)
    (packed (List.rev files));
  check bool "an archive is whole 512-byte blocks" true
    (String.length (packed files) mod 512 = 0);
  check bool "no files is refused" true
    (String.starts_with ~prefix:"check_deliverable_empty" (refusal []));
  check bool "a path named twice is refused" true
    (String.starts_with ~prefix:"check_deliverable_duplicate_path"
       (refusal [ "a.txt", "1"; "a.txt", "2" ]));
  check bool "a file name over 100 bytes is refused" true
    (String.starts_with ~prefix:"check_deliverable_path_too_long"
       (refusal [ "site/" ^ String.make 101 'n', "x" ]))
;;

let channel =
  match Keeper_continuation_channel.dashboard ~thread_id:"thread-1" with
  | Ok channel -> channel
  | Error error -> fail error
;;

let group_id raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok id -> id
  | Error error -> fail error
;;

(* The box unpacks the archive with the system's tar and passes only when
   every file came through with its bytes, the long path included. *)
let check_argv =
  [ "sh"
  ; "-c"
  ; String.concat " && "
      [ "tar -xf deliverable.tar"
      ; "test \"$(cat site/index.html)\" = '<h1>hi</h1>'"
      ; "test \"$(cat site/a.css)\" = 'body{}'"
      ; Printf.sprintf "test \"$(cat %s)\" = deep" deep_path
      ; "echo '{\"result\":\"passed\"}'"
      ]
  ]
;;

let page_check ~harness_sha256 argv =
  match
    Keeper_group_check.make ~name:"page" ~runner:(Some "web-checker")
      ~harness_sha256:(Some harness_sha256) ~timeout_sec:(Some 10) ~argv ~steps:[ "render" ]
  with
  | Ok definition -> definition
  | Error error -> fail error
;;

(* The folder [keeper-d]'s own files are in, on this host. *)
let producer_root config =
  match Verification_producer.resolve ~config ~producer:"keeper-d" with
  | Ok (Verification_producer.Host (host, _)) -> Store.bound_host_root host
  | Ok (Verification_producer.Endpoint _) -> fail "a Docker Keeper's files are on the host"
  | Error error -> fail error
;;

let save_produced config (path, content) =
  let file = Filename.concat (producer_root config) path in
  Fs_compat.mkdir_p (Filename.dirname file);
  save file content
;;

(* [keeper-d] is a Docker Keeper in group [pages], whose check [page] runs
   [argv]; its files are on the host. [keeper-a], the fixture's remote
   Keeper, is in no group. The backlog holds one Task, whose id comes last. *)
let setup argv =
  let base_path, _box_root, ssh_bin = fixture () in
  let harness_sha256 =
    match
      Keeper_check_harness_store.put
        ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
        "HARNESS-BYTES"
    with
    | Ok sha256 -> sha256
    | Error error -> fail (Keeper_check_harness_store.put_error_to_string error)
  in
  save_keeper ~base_path "keeper-d"
    "[keeper]\ninstructions = \"docker test keeper\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ngroup = \"pages\"\n";
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let group : Keeper_group_config.t =
    { id = group_id "pages"
    ; name = "Pages"
    ; description = ""
    ; instructions = ""
    ; goals = []
    ; required_identities = []
    ; checks = [ page_check ~harness_sha256 argv ]
    }
  in
  (match Keeper_group_config.save_atomic ~config_root group with
   | Ok () -> ()
   | Error error -> fail error);
  let config = Workspace.default_config base_path in
  let (_ : string) = Workspace.init config ~agent_name:None in
  let task =
    match
      Workspace.add_task_with_result config ~title:"the page" ~priority:2 ~description:""
    with
    | Ok created -> created.Workspace.task_id
    | Error error -> fail (Workspace.add_task_error_to_string error)
  in
  List.iter (save_produced config) files;
  let record =
    Record.replay
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) Record.storage_filename)
  in
  let publish_end ~happened_at:(_ : float) (_ : Patchbay_producer.check_finish) = Ok () in
  let service =
    Service.create ~ssh_bin ~base_path ~record ~on_change:ignore ~publish_end ()
  in
  config, service, task
;;

let call service ~sw ~config ~keeper name args =
  Tool.run service ~sw ~config ~keeper ~continuation_channel:(Some channel) ~name ~args
;;

let answer (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Completed () ->
    (match execution.data with
     | Some data -> data
     | None -> fail "the answer has no data")
  | Tool_result.Deferred () | Tool_result.Failed _ ->
    fail ("the call did not complete: " ^ execution.raw_output)
;;

let refused what ~prefix (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Failed _ ->
    let contains =
      let n = String.length prefix and h = String.length execution.raw_output in
      let rec at i = i + n <= h && (String.equal (String.sub execution.raw_output i n) prefix || at (i + 1)) in
      at 0
    in
    if not contains then failf "%s: expected %S in %s" what prefix execution.raw_output
  | Tool_result.Completed () | Tool_result.Deferred () ->
    failf "%s: expected a refusal, got %s" what execution.raw_output
;;

let start_args ?(check = "page") ~task artifacts =
  `Assoc
    [ "check", `String check
    ; "task", `String task
    ; "artifacts", `List (List.map (fun reference -> `String reference) artifacts)
    ]
;;

let artifacts = List.map (fun (path, _) -> "artifact:" ^ path) files

let until_ended env service run_id =
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
    let rec poll () =
      match Record.find (Service.record service) ~run_id with
      | Some ({ status = Ended completion; _ } as run) -> run, completion
      | Some { status = Running; _ } | None ->
        Eio.Time.sleep (Eio.Stdenv.clock env) 0.05;
        poll ()
    in
    poll ())
;;

let string_member name json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`String value) -> value
     | Some _ | None -> failf "no string %s in %s" name (Yojson.Safe.to_string json))
  | _ -> failf "not an object: %s" (Yojson.Safe.to_string json)
;;

let test_a_member_checks_its_files () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config, service, task = setup check_argv in
  let started =
    answer
      (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
         (start_args ~task artifacts))
  in
  check string "a started run is running" "running" (string_member "state" started);
  let run_id = string_member "run_id" started in
  let run, completion = until_ended env service run_id in
  (match completion.outcome with
   | Record.Judged { verdict = Passed; _ } -> ()
   | Record.Judged { verdict = Failed _ | Stopped _; _ }
   | Record.Not_judged _ | Record.Timed_out | Record.Box_failed _ | Record.Command_unreached _
   | Record.Cancelled _ | Record.Interrupted | Record.Run_raised _ ->
     failf "the box did not get the files whole: %s"
       (Yojson.Safe.to_string (Record.outcome_to_yojson completion.outcome)));
  check string "the run keeps its Task" task run.registration.task;
  check (list string) "the run keeps the paths, sorted"
    (List.sort String.compare (List.map fst files))
    run.registration.artifacts;
  check string "the run keeps the archive's address"
    Agent_core_sha256.(digest_string (packed files) |> to_hex)
    run.registration.deliverable_sha256;
  check string "the starter reads how it ended" "ended"
    (string_member "state"
       (answer
          (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_status"
             (`Assoc [ "run_id", `String run_id ]))));
  refused "another Keeper reads it" ~prefix:"check_run_not_yours"
    (call service ~sw ~config ~keeper:"keeper-a" "keeper_check_status"
       (`Assoc [ "run_id", `String run_id ]));
  refused "another Keeper cancels it" ~prefix:"check_run_not_yours"
    (call service ~sw ~config ~keeper:"keeper-a" "keeper_check_cancel"
       (`Assoc [ "run_id", `String run_id ]));
  check string "cancelling an ended run leaves it" "already_ended"
    (string_member "cancel"
       (answer
          (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_cancel"
             (`Assoc [ "run_id", `String run_id ]))))
;;

(* While a run is going only its starter reads or stops it. *)
let test_a_running_run_is_its_starters () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config, service, task = setup [ "sh"; "-c"; "exec sleep 10" ] in
  let run_id =
    string_member "run_id"
      (answer
         (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
            (start_args ~task artifacts)))
  in
  let by keeper name = call service ~sw ~config ~keeper name (`Assoc [ "run_id", `String run_id ]) in
  check string "the starter reads it running" "running"
    (string_member "state" (answer (by "keeper-d" "keeper_check_status")));
  refused "another Keeper reads it" ~prefix:"check_run_not_yours"
    (by "keeper-a" "keeper_check_status");
  refused "another Keeper stops it" ~prefix:"check_run_not_yours"
    (by "keeper-a" "keeper_check_cancel");
  check string "the starter stops it" "stop_requested"
    (string_member "cancel" (answer (by "keeper-d" "keeper_check_cancel")));
  let _, completion = until_ended env service run_id in
  check bool "it ends cancelled by its Keeper" true
    (match completion.outcome with
     | Record.Cancelled Record.By_keeper -> true
     | Record.Cancelled Record.By_operator
     | Record.Judged _ | Record.Not_judged _ | Record.Timed_out | Record.Box_failed _
     | Record.Command_unreached _ | Record.Interrupted | Record.Run_raised _ -> false)
;;

let test_a_start_is_refused_before_anything_runs () =
  with_eio_env
  @@ fun _env ->
  Eio.Switch.run
  @@ fun sw ->
  let config, service, task = setup check_argv in
  refused "a Keeper in no group" ~prefix:"check_not_a_member"
    (call service ~sw ~config ~keeper:"keeper-a" "keeper_check_start" (start_args ~task artifacts));
  refused "a check the group does not define" ~prefix:"Unknown_check: group pages has no check \"spelling\"; its checks are page"
    (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
       (start_args ~check:"spelling" ~task artifacts));
  refused "a Task that is not there" ~prefix:"Unknown_task: there is no Task \"task-999\""
    (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
       (start_args ~task:"task-999" artifacts));
  refused "a path without artifact:" ~prefix:"is not artifact:<path"
    (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
       (start_args ~task [ "site/index.html" ]));
  let gone =
    call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
      (start_args ~task [ "artifact:site/gone.html" ])
  in
  refused "a file that is not there" ~prefix:"check_file_unread: artifact:site/gone.html" gone;
  (* Asking again names the same absent file, so it is the Keeper's to fix,
     not a box that may answer later. *)
  check bool "a file that is not there is refused, not unavailable" true
    (match gone.disposition with
     | Tool_result.Failed Tool_result.Policy_rejection -> true
     | Tool_result.Failed _ | Tool_result.Completed () | Tool_result.Deferred () -> false);
  refused "a path named twice" ~prefix:"artifact:site/a.css is named twice"
    (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
       (start_args ~task [ "artifact:site/a.css"; "artifact:site/a.css" ]));
  check int "nothing ran" 0 (List.length (Record.runs (Service.record service)))
;;

(* A Task submission that names a run keeps what the run's record said, with
   masc's own comparison of the submitted files with the ones the run saw.
   What the answer is never refuses the submission; a run the record cannot
   show does, before anything is stored. *)
let test_a_submission_keeps_the_run_it_names () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config, service, task_id = setup check_argv in
  let base_path = config.Workspace.base_path in
  let run_id =
    string_member "run_id"
      (answer
         (call service ~sw ~config ~keeper:"keeper-d" "keeper_check_start"
            (start_args ~task:task_id artifacts)))
  in
  let (_ : Record.run), completion = until_ended env service run_id in
  let checked = "check:" ^ run_id in
  let task =
    List.find
      (fun (task : Masc_domain.task) -> String.equal task.id task_id)
      (Workspace.get_tasks_safe config)
  in
  let submit verification_id evidence_refs =
    Result.bind
      (Verification_protocol.prepare_submit_request ~config ~task_id ~assignee:"keeper-d"
         ~verification_id
         ~claim:(Masc_domain.Completion_evidence { evidence_refs }))
      (fun write_request -> write_request ~task)
  in
  let not_submitted what expected verification_id evidence_refs =
    check (result unit string) what (Error expected) (submit verification_id evidence_refs);
    check bool (what ^ ": no request is stored") true
      (Verification.load_request_opt base_path verification_id = Ok None)
  in
  not_submitted "a server that keeps no record of checks" Service.not_installed "vrf-unkept"
    (checked :: artifacts);
  (* A process installs the service once; no other test here does. It reads
     the record that the run above was written to. *)
  (match
     Service.boot ~base_path ~on_change:ignore
       ~publish_end:(fun ~happened_at:(_ : float) (_ : Patchbay_producer.check_finish) -> Ok ())
   with
   | Ok (_ : Service.t) -> ()
   | Error `Already_installed -> fail "a service of check runs was already installed");
  not_submitted "a run no one started"
    "check_evidence_unknown_run: the record has no check run \"run-no-one-started\""
    "vrf-unknown"
    ("check:run-no-one-started" :: artifacts);
  let submitted verification_id evidence_refs =
    (match submit verification_id evidence_refs with
     | Ok () -> ()
     | Error detail -> failf "%s was refused: %s" verification_id detail);
    let items =
      match Verification.load_request base_path verification_id with
      | Error detail -> fail detail
      | Ok request ->
        (match Yojson.Safe.Util.member "submitted_evidence" request.output with
         | `List items -> items
         | _ -> fail "the request has no submitted evidence")
    in
    match
      List.filter_map
        (fun item ->
           match Store.submitted_evidence_item_of_yojson item with
           | Error detail -> fail detail
           | Ok (Evidence_check { reference; run; files }) -> Some (reference, run, files)
           | Ok
               ( Evidence_collaboration _ | Evidence_note _ | Evidence_artifact _
               | Evidence_artifact_body _ | Evidence_invalid_reference
               | Evidence_artifact_unreadable _ | Evidence_artifact_binary _ ) -> None)
        items
    with
    | [ item ] -> item
    | found -> failf "%s keeps %d check runs" verification_id (List.length found)
  in
  let diagnostics verification_id =
    match
      Store.submission_receipt ~base_path ~request_id:verification_id ~task_id
        ~worker:"keeper-d"
    with
    | Ok receipt ->
      Yojson.Safe.Util.(receipt |> member "diagnostics" |> to_list)
      |> List.filter (fun item -> Yojson.Safe.Util.member "kind" item = `String "check")
    | Error failure ->
      fail (Store.evidence_access_failure_to_string ~request_id:verification_id failure)
  in
  let compared what expected verification_id evidence_refs =
    let reference, (_ : (string * Yojson.Safe.t) list), files =
      submitted verification_id evidence_refs
    in
    check string (what ^ ": the run it names") checked reference;
    check bool what true (files = expected);
    check (list string) (what ^ ": the producer is told unless they are the same")
      (match expected with
       | Store.Same_as_checked -> []
       | Store.Partly_checked _ | Store.Differs_from_checked | Store.Not_compared _ ->
         [ Yojson.Safe.to_string
             (Store.submitted_evidence_item_metadata_to_yojson
                (Evidence_check { reference = checked; run = []; files = expected }))
         ])
      (List.map Yojson.Safe.to_string (diagnostics verification_id))
  in
  compared "the files the run saw" Same_as_checked "vrf-same" (checked :: artifacts);
  save_produced config ("notes.txt", "what changed\n");
  compared "a file the run did not see beside them"
    (Partly_checked { unchecked = Store.Unchecked ("artifact:notes.txt", []) })
    "vrf-more"
    (checked :: "artifact:notes.txt" :: artifacts);
  compared "one of them left out" Differs_from_checked "vrf-fewer"
    (checked :: List.tl artifacts);
  save_produced config ("site/a.css", "body{color:red}\n");
  compared "one of them changed since" Differs_from_checked "vrf-changed"
    (checked :: artifacts);
  Sys.remove (Filename.concat (producer_root config) "site/a.css");
  compared "one of them gone since"
    (Not_compared
       { reference = "artifact:site/a.css"
       ; reason = Store.evidence_read_failure_code Evidence_missing
       })
    "vrf-gone" (checked :: artifacts);
  let (_ : string), run, (_ : Store.checked_files) =
    submitted "vrf-run" (checked :: artifacts)
  in
  check bool "the copy has the run's Task and how it ended" true
    (List.assoc_opt "task" run = Some (`String task_id)
     && List.assoc_opt "outcome" run = Some (Record.outcome_to_yojson completion.outcome))
;;

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--box-stub"
  then box_stub_main ()
  else
    run "keeper_check_run_tool"
      [ ( "deliverable"
        , [ test_case "the same files make the same archive" `Quick
              test_the_same_files_make_the_same_archive
          ] )
      ; ( "tools"
        , [ test_case "a member checks its files" `Quick test_a_member_checks_its_files
          ; test_case "a running run is its starter's" `Quick
              test_a_running_run_is_its_starters
          ; test_case "a start is refused before anything runs" `Quick
              test_a_start_is_refused_before_anything_runs
          ] )
      ; ( "evidence"
        , [ test_case "a submission keeps the run it names" `Quick
              test_a_submission_keeps_the_run_it_names
          ] )
      ]
;;
