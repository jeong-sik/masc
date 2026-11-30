(** MCP protocol task store: the record a [tasks/get] poll reads.

    Pinned here: the id is on disk before {!Mcp_task_store.create} returns,
    a fresh read by id (what a reconnected client or restarted server does)
    sees the same record, terminal statuses never move, a cancel wins over a
    late executor result, and no status changes because time passed. *)

module S = Masc.Mcp_task_store

let check = Alcotest.check
let string_ = Alcotest.string
let bool_ = Alcotest.bool
let yojson = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let owner = { S.workspace = "fixture"; agent_name = "fixture-client" }
let stranger = { S.workspace = "fixture"; agent_name = "someone-else" }
let t0 = "2026-12-01T00:00:00Z"
let t1 = "2026-12-01T00:00:05Z"
let t2 = "2026-12-01T00:00:09Z"

let with_base f =
  let dir = Filename.temp_dir "masc-mcp-task-store-" "" in
  f dir

let ok_or_fail = function
  | Ok v -> v
  | Error e -> Alcotest.fail (S.error_to_string e)

let error_name = function
  | Ok _ -> "ok"
  | Error (S.Invalid_task_id _) -> "invalid_task_id"
  | Error (S.Not_found _) -> "not_found"
  | Error (S.Already_terminal _) -> "already_terminal"
  | Error (S.Storage_failed _) -> "storage_failed"
  | Error (S.Corrupt_record _) -> "corrupt_record"

let record_file ~base_path task_id =
  Filename.concat
    (Filename.concat (Filename.concat base_path ".masc") "mcp-tasks")
    (task_id ^ ".json")

let read_disk_status ~base_path task_id =
  let json = Yojson.Safe.from_file (record_file ~base_path task_id) in
  Yojson.Safe.Util.(json |> member "status" |> member "kind" |> to_string)

let test_create_is_on_disk_before_it_returns () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  check bool_ "record file exists when create returns" true
    (Sys.file_exists (record_file ~base_path r.task_id));
  check string_ "persisted status" "working" (read_disk_status ~base_path r.task_id);
  check bool_ "id shape" true
    (String.length r.task_id = 40
     && String.equal (String.sub r.task_id 0 8) "mcptask-")

let test_a_fresh_read_by_id_sees_the_same_record () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  let _ =
    ok_or_fail
      (S.transition ~base_path ~task_id:r.task_id ~status_message:"round 2 of 3"
         ~now:t1 S.Working)
  in
  (* Nothing but base_path and the id: what a reconnected client's poll, or
     a restarted server, has to go on. *)
  let again = ok_or_fail (S.get ~base_path ~owner r.task_id) in
  check yojson "same task object"
    (`Assoc
        [ "taskId", `String r.task_id
        ; "status", `String "working"
        ; "statusMessage", `String "round 2 of 3"
        ; "createdAt", `String t0
        ; "lastUpdatedAt", `String t1
        ; "ttl", `Null
        ; "pollInterval", `Int S.default_poll_interval_ms
        ])
    (S.to_task_json again);
  check bool_ "listed for its owner" true
    (List.exists
       (fun (x : S.record) -> String.equal x.task_id r.task_id)
       (ok_or_fail (S.list ~base_path ~owner)))

let test_status_walk_through_every_wire_name () =
  with_base @@ fun base_path ->
  let walk final =
    let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
    let task_id = r.task_id in
    let seen = ref [ S.status_wire_name r.status ] in
    List.iter
      (fun status ->
         let r = ok_or_fail (S.transition ~base_path ~task_id ~now:t1 status) in
         seen := S.status_wire_name r.status :: !seen;
         check string_ "disk follows" (S.status_wire_name status)
           (read_disk_status ~base_path task_id))
      [ S.Input_required; S.Working; final ];
    (task_id, List.rev !seen)
  in
  let completed_id, completed =
    walk (S.Completed (`Assoc [ "content", `List [] ]))
  in
  check (Alcotest.list string_) "to completed"
    [ "working"; "input_required"; "working"; "completed" ] completed;
  (match S.result_view (ok_or_fail (S.get ~base_path ~owner completed_id)) with
   | S.Result_ready json ->
     check yojson "result verbatim" (`Assoc [ "content", `List [] ]) json
   | S.Result_error _ | S.Result_cancelled | S.Result_pending _ ->
     Alcotest.fail "completed task must expose its result");
  let failed_id, failed =
    walk (S.Failed { code = -32603; message = "reviewer crashed" })
  in
  check (Alcotest.list string_) "to failed"
    [ "working"; "input_required"; "working"; "failed" ] failed;
  match S.result_view (ok_or_fail (S.get ~base_path ~owner failed_id)) with
  | S.Result_error { code; message } ->
    check Alcotest.int "code" (-32603) code;
    check string_ "message" "reviewer crashed" message
  | S.Result_ready _ | S.Result_cancelled | S.Result_pending _ ->
    Alcotest.fail "failed task must expose its error"

let test_a_terminal_status_never_moves () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  let _ =
    ok_or_fail
      (S.transition ~base_path ~task_id:r.task_id ~now:t1 (S.Completed `Null))
  in
  List.iter
    (fun status ->
       check string_ "refused" "already_terminal"
         (error_name (S.transition ~base_path ~task_id:r.task_id ~now:t2 status)))
    [ S.Working
    ; S.Input_required
    ; S.Failed { code = 1; message = "late" }
    ; S.Cancelled
    ; S.Completed (`String "second")
    ];
  check string_ "disk unchanged" "completed" (read_disk_status ~base_path r.task_id);
  check string_ "cancel after finish" "already_terminal"
    (error_name (S.cancel ~base_path ~owner ~task_id:r.task_id ~now:t2))

let test_cancel_wins_over_a_late_executor_result () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  let c = ok_or_fail (S.cancel ~base_path ~owner ~task_id:r.task_id ~now:t1) in
  check string_ "cancelled" "cancelled" (S.status_wire_name c.status);
  (* The work was not stopped; its result arrives later and is dropped. *)
  check string_ "late result refused" "already_terminal"
    (error_name
       (S.transition ~base_path ~task_id:r.task_id ~now:t2 (S.Completed `Null)));
  match S.result_view (ok_or_fail (S.get ~base_path ~owner r.task_id)) with
  | S.Result_cancelled -> ()
  | S.Result_ready _ | S.Result_error _ | S.Result_pending _ ->
    Alcotest.fail "cancelled task must stay cancelled"

let test_another_caller_sees_not_found () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  check string_ "get" "not_found" (error_name (S.get ~base_path ~owner:stranger r.task_id));
  check string_ "cancel" "not_found"
    (error_name (S.cancel ~base_path ~owner:stranger ~task_id:r.task_id ~now:t1));
  check string_ "still working" "working" (read_disk_status ~base_path r.task_id);
  check Alcotest.int "stranger lists nothing" 0
    (List.length (ok_or_fail (S.list ~base_path ~owner:stranger)));
  check string_ "never issued" "not_found"
    (error_name (S.get ~base_path ~owner ("mcptask-" ^ String.make 32 'a')))

let test_ids_are_checked_before_any_path_is_built () =
  with_base @@ fun base_path ->
  List.iter
    (fun id ->
       check string_ id "invalid_task_id" (error_name (S.get ~base_path ~owner id));
       check string_ id "invalid_task_id"
         (error_name (S.transition ~base_path ~task_id:id ~now:t0 S.Cancelled)))
    [ ""
    ; "../../etc/passwd"
    ; "mcptask-" ^ String.make 32 'A'
    ; "mcptask-" ^ String.make 31 'a'
    ; "mcptask-" ^ String.make 31 'a' ^ "/"
    ; "task-" ^ String.make 35 'a'
    ]

let test_unreadable_records_are_errors_not_defaults () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  let path = record_file ~base_path r.task_id in
  let rewrite_status status =
    let json =
      match Yojson.Safe.from_file path with
      | `Assoc fields ->
        `Assoc
          (List.map
             (fun (k, v) -> if String.equal k "status" then (k, status) else (k, v))
             fields)
      | other -> other
    in
    Yojson.Safe.to_file path json
  in
  rewrite_status (`Assoc [ "kind", `String "paused" ]);
  check string_ "unknown kind" "corrupt_record" (error_name (S.get ~base_path ~owner r.task_id));
  check string_ "list does not skip it" "corrupt_record" (error_name (S.list ~base_path ~owner));
  rewrite_status (`Assoc [ "kind", `String "failed"; "message", `String "x" ]);
  check string_ "failed without code" "corrupt_record"
    (error_name (S.get ~base_path ~owner r.task_id));
  let oc = open_out path in
  output_string oc "{not json";
  close_out oc;
  check string_ "not json" "corrupt_record" (error_name (S.get ~base_path ~owner r.task_id))


(* --- JSON-RPC methods ------------------------------------------------------ *)

module M = Masc.Mcp_task_methods

let rpc_id = `Int 7
let no_wait ~ms:_ = Alcotest.fail "this call must not wait"
let call ?(wait = no_wait) ~base_path ?(as_ = owner) method_ params =
  M.handle ~base_path ~owner:as_ ~now:(fun () -> t2) ~wait ~id:rpc_id method_ params

let task_param task_id = Some (`Assoc [ "taskId", `String task_id ])
let member = Yojson.Safe.Util.member

let error_code json =
  match member "error" json with
  | `Null -> None
  | e -> Some (Yojson.Safe.Util.to_int (member "code" e))

let test_method_names_are_exact () =
  check bool_ "get" true (M.method_of_string "tasks/get" = Some M.Get);
  check bool_ "result" true (M.method_of_string "tasks/result" = Some M.Result);
  check bool_ "cancel" true (M.method_of_string "tasks/cancel" = Some M.Cancel);
  check bool_ "list" true (M.method_of_string "tasks/list" = Some M.List);
  List.iter
    (fun name -> check bool_ name true (M.method_of_string name = None))
    [ "tasks/Get"; "tasks/get "; "tasks"; "tasks/getx"; "" ]

let test_get_answers_from_disk () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  let json = call ~base_path M.Get (task_param r.task_id) in
  check yojson "result is the task" (S.to_task_json r) (member "result" json);
  check yojson "id echoed" rpc_id (member "id" json)

let test_result_waits_without_a_deadline_until_terminal () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  let waits = ref [] in
  let wait ~ms =
    waits := ms :: !waits;
    match List.length !waits with
    | 1 ->
      ignore (ok_or_fail (S.transition ~base_path ~task_id:r.task_id ~now:t1 S.Input_required))
    | 2 ->
      ignore (ok_or_fail (S.transition ~base_path ~task_id:r.task_id ~now:t1 S.Working))
    | _ ->
      ignore
        (ok_or_fail
           (S.transition ~base_path ~task_id:r.task_id ~now:t2
              (S.Completed (`Assoc [ "content", `List [ `String "done" ] ]))))
  in
  let json = call ~wait ~base_path M.Result (task_param r.task_id) in
  check (Alcotest.list Alcotest.int) "waited at pollInterval each time"
    [ S.default_poll_interval_ms; S.default_poll_interval_ms; S.default_poll_interval_ms ]
    !waits;
  check yojson "result with related-task meta"
    (`Assoc
        [ ( "_meta"
          , `Assoc
              [ ( "io.modelcontextprotocol/related-task"
                , `Assoc [ "taskId", `String r.task_id ] )
              ] )
        ; "content", `List [ `String "done" ]
        ])
    (member "result" json)

let test_result_of_failed_and_cancelled_tasks () =
  with_base @@ fun base_path ->
  let failed = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
  ignore
    (ok_or_fail
       (S.transition ~base_path ~task_id:failed.task_id ~now:t1
          (S.Failed { code = -32004; message = "reviewer crashed" })));
  check (Alcotest.option Alcotest.int) "failed passes its code" (Some (-32004))
    (error_code (call ~base_path M.Result (task_param failed.task_id)));
  let cancelled = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
  let c = call ~base_path M.Cancel (task_param cancelled.task_id) in
  check string_ "cancel returns the task" "cancelled"
    (Yojson.Safe.Util.to_string (member "status" (member "result" c)));
  check (Alcotest.option Alcotest.int) "cancelled has no result" (Some (-32602))
    (error_code (call ~base_path M.Result (task_param cancelled.task_id)));
  check (Alcotest.option Alcotest.int) "second cancel refused" (Some (-32602))
    (error_code (call ~base_path M.Cancel (task_param cancelled.task_id)))

let test_bad_requests_are_invalid_params () =
  with_base @@ fun base_path ->
  let r = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  List.iter
    (fun (label, json) ->
       check (Alcotest.option Alcotest.int) label (Some (-32602)) (error_code json))
    [ "no params", call ~base_path M.Get None
    ; "taskId not a string", call ~base_path M.Get (Some (`Assoc [ "taskId", `Int 1 ]))
    ; "malformed id", call ~base_path M.Get (task_param "../x")
    ; "never issued", call ~base_path M.Get (task_param ("mcptask-" ^ String.make 32 'b'))
    ; "someone else's", call ~base_path ~as_:stranger M.Get (task_param r.task_id)
    ; "someone else's cancel", call ~base_path ~as_:stranger M.Cancel (task_param r.task_id)
    ; "list cursor", call ~base_path M.List (Some (`Assoc [ "cursor", `String "x" ]))
    ];
  check string_ "stranger's cancel changed nothing" "working"
    (read_disk_status ~base_path r.task_id)

let test_list_shows_only_the_callers_tasks () =
  with_base @@ fun base_path ->
  let mine = ok_or_fail (S.create ~base_path ~owner ~tool_name:"masc_fusion" ~now:t0) in
  let _theirs = ok_or_fail (S.create ~base_path ~owner:stranger ~tool_name:"masc_fusion" ~now:t1) in
  let json = call ~base_path M.List None in
  check yojson "only mine" (`List [ S.to_task_json mine ])
    (member "tasks" (member "result" json))

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Alcotest.run "Mcp_task_store"
    [ ( "durability"
      , [ Alcotest.test_case "create is on disk before it returns" `Quick
            test_create_is_on_disk_before_it_returns
        ; Alcotest.test_case "a fresh read by id sees the same record" `Quick
            test_a_fresh_read_by_id_sees_the_same_record
        ; Alcotest.test_case "unreadable records are errors, not defaults" `Quick
            test_unreadable_records_are_errors_not_defaults
        ] )
    ; ( "status"
      , [ Alcotest.test_case "walk through every wire name" `Quick
            test_status_walk_through_every_wire_name
        ; Alcotest.test_case "a terminal status never moves" `Quick
            test_a_terminal_status_never_moves
        ; Alcotest.test_case "cancel wins over a late executor result" `Quick
            test_cancel_wins_over_a_late_executor_result
        ] )
    ; ( "access"
      , [ Alcotest.test_case "another caller sees not found" `Quick
            test_another_caller_sees_not_found
        ; Alcotest.test_case "ids are checked before any path is built" `Quick
            test_ids_are_checked_before_any_path_is_built
        ] )
    ; ( "methods"
      , [ Alcotest.test_case "method names are exact" `Quick test_method_names_are_exact
        ; Alcotest.test_case "tasks/get answers from disk" `Quick test_get_answers_from_disk
        ; Alcotest.test_case "tasks/result waits without a deadline until terminal" `Quick
            test_result_waits_without_a_deadline_until_terminal
        ; Alcotest.test_case "tasks/result of failed and cancelled tasks" `Quick
            test_result_of_failed_and_cancelled_tasks
        ; Alcotest.test_case "bad requests are invalid params" `Quick
            test_bad_requests_are_invalid_params
        ; Alcotest.test_case "tasks/list shows only the caller's tasks" `Quick
            test_list_shows_only_the_callers_tasks
        ] )
    ]
