open Alcotest
module Detail = Server_dashboard_task_detail

let task ?links ?handoff id description =
  let json = `Assoc ([
    "id", `String id; "title", `String "Complete task";
    "description", `String description; "priority", `Int 2;
    "status", `String "todo"; "files", `List [];
    "created_at", `String "2026-09-09T00:00:00Z";
    "contract", `Assoc [
      "completion_contract", `List [`String "Verify the visible result"];
      "required_evidence", `List [`String "artifact://proof"];
      "inspect_gate_evidence", `List []; "verify_gate_evidence", `List []]
  ] @ (match links with None -> [] | Some links -> ["execution_links", links])
    @ (match handoff with None -> [] | Some handoff -> ["handoff_context", handoff])) in
  match Masc_domain.task_of_yojson json with
  | Ok task -> task
  | Error detail -> fail detail

let test_complete_task () =
  let description = String.make 65536 'x' ^ " 마지막 검색어" in
  let selected = task "task-selected" description in
  let index = Hashtbl.create 1 in
  Hashtbl.add index selected.id ["goal-1"];
  let response = Detail.find ~tasks:[task "task-other" "other"; selected]
    ~goal_task_index:index ~task_id:" task-selected " in
  let status, body = Detail.response response in
  check bool "found" true (status = `OK);
  let open Yojson.Safe.Util in
  let row = member "task" body in
  check string "exact task selected" selected.id (row |> member "id" |> to_string);
  check string "full description including distant search text" description
    (row |> member "description" |> to_string);
  check string "goal linkage retained" "goal-1" (row |> member "goal_id" |> to_string);
  check string "completion criterion retained" "Verify the visible result"
    (row |> member "contract" |> member "completion_contract" |> to_list |> List.hd |> to_string);
  check string "required evidence retained" "artifact://proof"
    (row |> member "contract" |> member "required_evidence" |> to_list |> List.hd |> to_string)

let test_missing () =
  let index = Hashtbl.create 0 in
  let check_status id expected =
    let status, body = Detail.find ~tasks:[task "task-1" "body"]
      ~goal_task_index:index ~task_id:id |> Detail.response in
    check bool "distinct HTTP failure" true (status = expected);
    check bool "failure does not masquerade as task" false
      (match body with `Assoc fields -> List.mem_assoc "task" fields | _ -> false)
  in
  check_status " \t" `Bad_request;
  check_status "task-missing" `Not_found

(* The TUI opens an original source Task through this response with the
   shared Task decoder, so the response must be that decoder's own encoding
   whether or not an execution ever claimed the Task. *)
let test_tui_reads_served_detail () =
  let index = Hashtbl.create 0 in
  let reads_back name original =
    let status, body =
      Detail.find ~tasks:[original] ~goal_task_index:index ~task_id:original.Masc_domain.id
      |> Detail.response in
    check bool (name ^ ": found") true (status = `OK);
    let task_json = Yojson.Safe.Util.member "task" body in
    check string (name ^ ": exact task id") original.Masc_domain.id
      Yojson.Safe.Util.(task_json |> member "id" |> to_string);
    match Masc_domain.task_of_yojson task_json with
    | Ok decoded ->
        check bool (name ^ ": the wire decodes back to the same Task") true
          (Masc_domain.equal_task original decoded)
    | Error detail -> fail (name ^ ": " ^ detail)
  in
  reads_back "a Task no execution claimed" (task "task-unlinked" "body");
  reads_back "a claimed Task"
    (task "task-linked" "body"
       ~links:(`Assoc ["operation_id", `String "op-1"; "session_id", `String "trace-1"]))
  ;
  (* #38219: a stored handoff the decoder refuses reaches the TUI as the same
     unreadable value, not as a Task without a handoff. *)
  let unreadable = task "task-unreadable-handoff" "body"
      ~handoff:(`Assoc ["summary", `Int 7]) in
  (match unreadable.handoff_context with
   | Some (Masc_domain.Handoff_unreadable _) -> ()
   | Some (Masc_domain.Handoff_decoded _) | None ->
       fail "fixture handoff must be unreadable");
  reads_back "a Task whose stored handoff is unreadable" unreadable

let test_authoritative_storage () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "dashboard-task-detail-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Masc.Workspace.default_config base_path in
      check bool "fixture uses authoritative filesystem backend" true
        (match config.backend with
         | Workspace_utils_backend_setup.FileSystem _ -> true
         | Workspace_utils_backend_setup.Memory _ -> false);
      let check_read id expected =
        let status, body = Detail.read ~config ~task_id:(Some id) |> Detail.response in
        let status_name = function
          | `OK -> "200" | `Bad_request -> "400"
          | `Not_found -> "404" | `Service_unavailable -> "503" in
        check string ("authoritative storage status for " ^ id)
          (status_name expected) (status_name status);
        if status = `Service_unavailable then
          check string "storage diagnostics stay private" "task detail unavailable"
            Yojson.Safe.Util.(body |> member "error" |> to_string)
      in
      let missing_status, _ = Detail.read ~config ~task_id:None |> Detail.response in
      check bool "absent query is bad request before storage access" true
        (missing_status = `Bad_request);
      check_read " \t" `Bad_request;
      check_read "task-selected" `Service_unavailable;
      ignore (Masc.Workspace.init config ~agent_name:(Some "task-detail-test"));
      let backlog = match Workspace_backlog.read_backlog_r config with
        | Ok backlog -> backlog
        | Error detail -> fail detail in
      Workspace_backlog.write_backlog config
        { backlog with tasks = [task "task-selected" "current body"] };
      check_read "task-selected" `OK;
      let corrupt path body =
        Out_channel.with_open_bin path (fun oc -> output_string oc body) in
      let links_path = Workspace_goal_index.goal_task_links_path config in
      corrupt links_path "{broken";
      check_read "task-selected" `Service_unavailable;
      Workspace_goal_index.write_goal_task_links config
        ["goal-1", ["task-selected"]];
      check_read "task-selected" `OK;
      (* A valid recovery registry must not hide failure of the current one. *)
      corrupt links_path "{broken";
      check_read "task-selected" `Service_unavailable;
      (* A missing task needs no goal registry read. *)
      check_read "task-missing" `Not_found;
      corrupt (Workspace_backlog.backlog_path config) "{broken";
      (* The writer retained a valid recovery snapshot, but it is not current. *)
      check_read "task-selected" `Service_unavailable;
      check_read "task-missing" `Service_unavailable)

(* The Tasks tab opens a link to a task its list does not hold through this
   response, and refuses an envelope it does not recognise. The four places a
   task can be, and the fields each answer carries, are pinned here. *)
let test_inspection_says_where_the_task_is_held () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "dashboard-task-inspection-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Masc.Workspace.default_config base_path in
      ignore (Masc.Workspace.init config ~agent_name:(Some "task-inspection-test"));
      let archived =
        { (task "task-archived" "moved out of the backlog") with
          Masc_domain.task_status =
            Masc_domain.Done
              { assignee = "worker"; completed_at = "2026-09-10T00:00:00Z"; notes = None }
        }
      in
      let deleted_task_id id =
        match Masc_domain.task_deletion_task_id_of_string id with
        | Ok id -> id
        | Error detail -> fail detail
      in
      let backlog = match Workspace_backlog.read_backlog_r config with
        | Ok backlog -> backlog
        | Error detail -> fail detail in
      Workspace_backlog.write_backlog config
        { backlog with
          tasks = [task "task-live" "still in the backlog"];
          task_deletion_receipts =
            [ { Masc_domain.deletion_id = "deletion-1"
              ; deleted_task_id = deleted_task_id "task-deleted"
              ; requested_at = "2026-09-11T00:00:00Z"
              ; phase = Masc_domain.Cleanup_verified
              }
            ; { Masc_domain.deletion_id = "deletion-2"
              ; deleted_task_id = deleted_task_id "task-deleted-unsettled"
              ; requested_at = "2026-09-12T00:00:00Z"
              ; phase = Masc_domain.Cleanup_required [ "goal link" ]
              } ]
        };
      (match Workspace_task_id.append_archive_tasks config [archived] with
       | Ok () -> ()
       | Error detail -> fail detail);
      let open Yojson.Safe.Util in
      (* [member] answers [`Null] for an absent key as well. The dashboard
         decoder refuses an answer that leaves [task] or [deletion] out, so the
         field has to be there and hold null. *)
      let present_and_null name body =
        match body with
        | `Assoc fields -> List.assoc_opt name fields = Some `Null
        | _ -> false
      in
      let inspect asked =
        let status, body =
          Detail.inspect ~config ~task_id:(Some asked) |> Detail.inspection_response in
        check bool ("an answer for " ^ asked) true (status = `OK);
        check string "schema" "masc.task-inspection/v1" (body |> member "schema" |> to_string);
        body
      in
      let held ?asked_as id observation =
        let body = inspect (Option.value asked_as ~default:id) in
        check string ("where " ^ id ^ " is held") observation
          (body |> member "observation" |> to_string);
        check string "the id that was looked up" id (body |> member "task_id" |> to_string);
        check string "the held task" id (body |> member "task" |> member "id" |> to_string);
        check bool "no deletion record beside a held task" true (present_and_null "deletion" body)
      in
      held "task-live" "backlog";
      held "task-archived" "archive";
      (* The id is trimmed before the lookup, and the answer names the trimmed one. *)
      held ~asked_as:" task-archived " "task-archived" "archive";
      let never = inspect "task-never" in
      check string "a task neither store holds" "not_observed"
        (never |> member "observation" |> to_string);
      check bool "no task for an unobserved id" true (present_and_null "task" never);
      check bool "no deletion record for an unobserved id" true (present_and_null "deletion" never);
      let deleted id ~requested_at ~cleanup =
        let body = inspect id in
        check string ("a deleted task: " ^ id) "deletion_recorded"
          (body |> member "observation" |> to_string);
        check bool "no task beside a deletion record" true (present_and_null "task" body);
        check string "when the deletion was asked for" requested_at
          (body |> member "deletion" |> member "requested_at" |> to_string);
        check string "the cleanup phase" cleanup
          (body |> member "deletion" |> member "cleanup" |> to_string)
      in
      deleted "task-deleted" ~requested_at:"2026-09-11T00:00:00Z" ~cleanup:"verified";
      deleted "task-deleted-unsettled" ~requested_at:"2026-09-12T00:00:00Z" ~cleanup:"required";
      let refused task_id =
        let status, _ = Detail.inspect ~config ~task_id |> Detail.inspection_response in
        check bool "a blank or absent id is a bad request" true (status = `Bad_request)
      in
      refused None;
      refused (Some " \t"))

let () = run "Dashboard task details" ["read", [
  test_case "complete selected task" `Quick test_complete_task;
  test_case "missing input and missing task" `Quick test_missing;
  test_case "the TUI reads the detail it is served" `Quick test_tui_reads_served_detail;
  test_case "authoritative storage failures" `Quick test_authoritative_storage;
  test_case "inspection says where the task is held" `Quick
    test_inspection_says_where_the_task_is_held]]
