(** MCP protocol task store: the record a [tasks/get] poll reads.

    Pinned here: the id is on disk before {!Mcp_task_store.create} returns,
    a fresh read by id (what a reconnected client or restarted server does)
    sees the same record, terminal statuses never move, a cancel request
    neither ends a task nor hides its real result, no status changes because
    time passed, and a task whose worker is gone ends as failed. *)

module S = Masc.Mcp_task_store

let check = Alcotest.check
let string_ = Alcotest.string
let bool_ = Alcotest.bool
let yojson = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal
let task_json record = `Assoc (S.task_fields record)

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
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
  check bool_ "record file exists when create returns" true
    (Sys.file_exists (record_file ~base_path r.task_id));
  check string_ "persisted status" "working" (read_disk_status ~base_path r.task_id);
  check bool_ "id shape" true
    (String.length r.task_id = 40
     && String.equal (String.sub r.task_id 0 8) "mcptask-")

let test_a_fresh_read_by_id_sees_the_same_record () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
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
        ; "ttlMs", `Null
        ; "pollIntervalMs", `Int S.default_poll_interval_ms
        ])
    (task_json again)

let test_a_finished_task_carries_its_outcome () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let finish ?status_message status =
    let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
    ignore
      (ok_or_fail (S.transition ~base_path ~task_id:r.task_id ?status_message ~now:t1 status));
    let expected_name = S.status_wire_name status in
    check string_ "disk follows" expected_name (read_disk_status ~base_path r.task_id);
    let json = task_json (ok_or_fail (S.get ~base_path ~owner r.task_id)) in
    check yojson "wire status" (`String expected_name) (Yojson.Safe.Util.member "status" json);
    json
  in
  let field name json = Yojson.Safe.Util.member name json in
  let result = `Assoc [ "content", `List [] ] in
  let completed = finish (S.Completed result) in
  check yojson "result verbatim" result (field "result" completed);
  check yojson "no error beside a result" `Null (field "error" completed);
  let failed = finish (S.Failed { code = -32603; message = "reviewer crashed" }) in
  check yojson "error"
    (`Assoc [ "code", `Int (-32603); "message", `String "reviewer crashed" ])
    (field "error" failed);
  check yojson "a failed task says why" (`String "reviewer crashed")
    (field "statusMessage" failed);
  check yojson "no result beside an error" `Null (field "result" failed)

let test_a_terminal_status_never_moves () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
  let _ =
    ok_or_fail
      (S.transition ~base_path ~task_id:r.task_id ~now:t1 (S.Completed `Null))
  in
  List.iter
    (fun status ->
       check string_ "refused" "already_terminal"
         (error_name (S.transition ~base_path ~task_id:r.task_id ~now:t2 status)))
    [ S.Working
    ; S.Failed { code = 1; message = "late" }
    ; S.Completed (`String "second")
    ];
  check string_ "cancel after finish" "already_terminal"
    (error_name (S.request_cancel ~base_path ~owner ~task_id:r.task_id ~now:t2))

let test_a_cancel_request_keeps_the_real_result () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
  let asked = ok_or_fail (S.request_cancel ~base_path ~owner ~task_id:r.task_id ~now:t1) in
  check string_ "the work goes on" "working" (S.status_wire_name asked.status);
  check bool_ "and the task says why" true (Option.is_some asked.status_message);
  let result = `Assoc [ "content", `List [ `String "deleted" ] ] in
  let done_ =
    ok_or_fail (S.transition ~base_path ~task_id:r.task_id ~now:t2 (S.Completed result))
  in
  check yojson "what really happened is recorded" result
    (Yojson.Safe.Util.member "result" (task_json done_));
  check bool_ "the note about the cancellation is gone" true
    (Option.is_none done_.status_message)

let test_another_caller_sees_not_found () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
  check string_ "get" "not_found" (error_name (S.get ~base_path ~owner:stranger r.task_id));
  check string_ "cancel" "not_found"
    (error_name (S.request_cancel ~base_path ~owner:stranger ~task_id:r.task_id ~now:t1));
  check string_ "still working" "working" (read_disk_status ~base_path r.task_id);
  check string_ "never issued" "not_found"
    (error_name (S.get ~base_path ~owner ("mcptask-" ^ String.make 32 'a')))

let test_ids_are_checked_before_any_path_is_built () =
  with_base @@ fun base_path ->
  List.iter
    (fun id ->
       check string_ id "invalid_task_id" (error_name (S.get ~base_path ~owner id));
       check string_ id "invalid_task_id"
         (error_name (S.transition ~base_path ~task_id:id ~now:t0 S.Working)))
    [ ""
    ; "../../etc/passwd"
    ; "mcptask-" ^ String.make 32 'A'
    ; "mcptask-" ^ String.make 31 'a'
    ; "mcptask-" ^ String.make 31 'a' ^ "/"
    ; "task-" ^ String.make 35 'a'
    ]

let test_unreadable_records_are_errors_not_defaults () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
  let path = record_file ~base_path r.task_id in
  let rewrite name value =
    let json =
      match Yojson.Safe.from_file path with
      | `Assoc fields ->
        `Assoc
          (List.map (fun (k, v) -> if String.equal k name then (k, value) else (k, v)) fields)
      | other -> other
    in
    Yojson.Safe.to_file path json
  in
  let rewrite_status = rewrite "status" in
  rewrite_status (`Assoc [ "kind", `String "paused" ]);
  check string_ "unknown kind" "corrupt_record" (error_name (S.get ~base_path ~owner r.task_id));
  rewrite_status (`Assoc [ "kind", `String "failed"; "message", `String "x" ]);
  check string_ "failed without code" "corrupt_record"
    (error_name (S.get ~base_path ~owner r.task_id));
  rewrite "schema" (`String "masc.mcp_task.v1");
  check string_ "an earlier record shape is a task nobody issued" "not_found"
    (error_name (S.get ~base_path ~owner r.task_id));
  let oc = open_out path in
  output_string oc "{not json";
  close_out oc;
  check string_ "not json" "corrupt_record" (error_name (S.get ~base_path ~owner r.task_id))


(* --- JSON-RPC methods ------------------------------------------------------ *)

module M = Masc.Mcp_task_methods

let rpc_id = `Int 7
let call ~base_path ?(as_ = owner) method_ params =
  M.handle ~base_path ~owner:as_ ~now:(fun () -> t2) ~id:rpc_id method_ params

let declared =
  ( "_meta"
  , `Assoc
      [ ( Mcp_transport_protocol.client_capabilities_meta_key
        , `Assoc [ "extensions", `Assoc [ M.extension_id, `Assoc [] ] ] )
      ] )

let task_param task_id = Some (`Assoc [ "taskId", `String task_id; declared ])
let member = Yojson.Safe.Util.member

let error_code json =
  match member "error" json with
  | `Null -> None
  | e -> Some (Yojson.Safe.Util.to_int (member "code" e))

let test_method_names_are_exact () =
  check bool_ "get" true (M.method_of_string "tasks/get" = Some M.Get);
  check bool_ "update" true (M.method_of_string "tasks/update" = Some M.Update);
  check bool_ "cancel" true (M.method_of_string "tasks/cancel" = Some M.Cancel);
  List.iter
    (fun name -> check bool_ name true (M.method_of_string name = None))
    [ "tasks/Get"; "tasks/get "; "tasks"; "tasks/getx"; ""; "tasks/result"; "tasks/list" ]

let result_fields json =
  match member "result" json with
  | `Assoc fields -> List.remove_assoc "_meta" fields
  | _ -> Alcotest.fail "expected a result object"

let test_get_answers_from_disk () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
  let json = call ~base_path M.Get (task_param r.task_id) in
  check yojson "result is the task"
    (`Assoc (("resultType", `String "complete") :: S.task_fields r))
    (`Assoc (result_fields json));
  check yojson "id echoed" rpc_id (member "id" json)

let empty_acknowledgement = `Assoc [ "resultType", `String "complete" ]

let test_update_and_cancel_only_acknowledge () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
  let acknowledges label method_ =
    check yojson label empty_acknowledgement
      (`Assoc (result_fields (call ~base_path method_ (task_param r.task_id))))
  in
  acknowledges "update of a working task" M.Update;
  check yojson "update changed nothing" (task_json r)
    (task_json (ok_or_fail (S.get ~base_path ~owner r.task_id)));
  acknowledges "cancel of a working task" M.Cancel;
  let asked = result_fields (call ~base_path M.Get (task_param r.task_id)) in
  check (Alcotest.option yojson) "still working" (Some (`String "working"))
    (List.assoc_opt "status" asked);
  check bool_ "with a statusMessage" true (List.mem_assoc "statusMessage" asked);
  let finished =
    ok_or_fail
      (S.transition ~base_path ~task_id:r.task_id ~now:t1 (S.Completed (`Assoc [])))
  in
  acknowledges "cancel of a finished task" M.Cancel;
  acknowledges "update of a finished task" M.Update;
  check yojson "the outcome stands" (task_json finished)
    (task_json (ok_or_fail (S.get ~base_path ~owner r.task_id)))

let test_the_extension_must_be_declared_on_the_request () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
  let params meta = Some (`Assoc (("taskId", `String r.task_id) :: meta)) in
  let capabilities value =
    [ "_meta", `Assoc [ Mcp_transport_protocol.client_capabilities_meta_key, value ] ]
  in
  List.iter
    (fun (label, method_, meta) ->
       let json = call ~base_path method_ (params meta) in
       check (Alcotest.option Alcotest.int) label (Some (-32021)) (error_code json);
       check yojson (label ^ ": names what is missing")
         (`Assoc
             [ ( "requiredCapabilities"
               , `Assoc
                   [ ( "extensions"
                     , `Assoc [ "io.modelcontextprotocol/tasks", `Assoc [] ] )
                   ] )
             ])
         (member "data" (member "error" json)))
    [ "get without _meta", M.Get, []
    ; "update without _meta", M.Update, []
    ; "cancel without _meta", M.Cancel, []
    ; "no extensions", M.Get, capabilities (`Assoc [])
    ; ( "another extension"
      , M.Get
      , capabilities (`Assoc [ "extensions", `Assoc [ "example/other", `Assoc [] ] ]) )
    ; ( "declared as true"
      , M.Get
      , capabilities (`Assoc [ "extensions", `Assoc [ M.extension_id, `Bool true ] ]) )
    ];
  check yojson "the refused cancel changed nothing" (task_json r)
    (task_json (ok_or_fail (S.get ~base_path ~owner r.task_id)))

let test_bad_requests_are_invalid_params () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:t0) in
  let never_issued = task_param ("mcptask-" ^ String.make 32 'b') in
  List.iter
    (fun (label, json) ->
       check (Alcotest.option Alcotest.int) label (Some (-32602)) (error_code json))
    [ "no taskId", call ~base_path M.Get (Some (`Assoc [ declared ]))
    ; ( "taskId not a string"
      , call ~base_path M.Get (Some (`Assoc [ "taskId", `Int 1; declared ])) )
    ; "malformed id", call ~base_path M.Get (task_param "../x")
    ; "never issued", call ~base_path M.Get never_issued
    ; "update of one never issued", call ~base_path M.Update never_issued
    ; "cancel of one never issued", call ~base_path M.Cancel never_issued
    ; "someone else's", call ~base_path ~as_:stranger M.Get (task_param r.task_id)
    ; "someone else's update", call ~base_path ~as_:stranger M.Update (task_param r.task_id)
    ; "someone else's cancel", call ~base_path ~as_:stranger M.Cancel (task_param r.task_id)
    ];
  check yojson "stranger's cancel changed nothing" (task_json r)
    (task_json (ok_or_fail (S.get ~base_path ~owner r.task_id)))


(* --- a call that outlives its answer --------------------------------------- *)

module R = Masc.Mcp_task_runner

let status_name = S.status_wire_name

let test_a_response_becomes_a_terminal_status () =
  let ok = `Assoc [ "jsonrpc", `String "2.0"; "id", `Int 1; "result", `Assoc [ "isError", `Bool true ] ] in
  (match R.status_of_response ok with
   | S.Completed result ->
     check yojson "tool-level error is still completed" (`Assoc [ "isError", `Bool true ]) result
   | other -> Alcotest.failf "expected completed, got %s" (status_name other));
  let err =
    `Assoc
      [ "jsonrpc", `String "2.0"; "id", `Int 1
      ; "error", `Assoc [ "code", `Int (-32602); "message", `String "bad args" ] ]
  in
  (match R.status_of_response err with
   | S.Failed { code; message } ->
     check Alcotest.int "code" (-32602) code;
     check string_ "message" "bad args" message
   | other -> Alcotest.failf "expected failed, got %s" (status_name other));
  List.iter
    (fun (label, json) ->
       match R.status_of_response json with
       | S.Failed { code; _ } -> check Alcotest.int label (-32603) code
       | other -> Alcotest.failf "%s: expected failed, got %s" label (status_name other))
    [ "not an object", `String "x"
    ; "neither", `Assoc [ "id", `Int 1 ]
    ; "both", `Assoc [ "result", `Null; "error", `Assoc [] ]
    ; "error without code", `Assoc [ "error", `Assoc [ "message", `String "m" ] ]
    ]

let started_task_id json =
  Yojson.Safe.Util.(json |> member "result" |> member "taskId" |> to_string)

let test_start_answers_before_the_call_finishes () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun server_sw ->
  let release, set_release = Eio.Promise.create () in
  let calls = ref 0 in
  let released = ref false in
  let run task_sw =
    Eio.Switch.on_release task_sw (fun () -> released := true);
    incr calls;
    Eio.Promise.await release;
    `Assoc [ "jsonrpc", `String "2.0"; "id", `Int 9; "result", `Assoc [ "content", `List [] ] ]
  in
  let settled, set_settled = Eio.Promise.create () in
  let response =
    Eio.Switch.run @@ fun _request_sw ->
    R.start ~on_settled:(Eio.Promise.resolve set_settled) ~sw:server_sw ~base_path ~owner
      ~tool_name:"masc_keeper_msg" ~now:(fun () -> t0) ~id:(`Int 9) run
  in
  check Alcotest.int "returned before executing the call" 0 !calls;
  let task_id = started_task_id response in
  check string_ "answered while the call runs" "working" (read_disk_status ~base_path task_id);
  check yojson "answer is the task"
    (`Assoc
        (("resultType", `String "task")
         :: S.task_fields (ok_or_fail (S.get ~base_path ~owner task_id))))
    (`Assoc (result_fields response));
  Eio.Promise.resolve set_release ();
  Eio.Promise.await settled;
  check Alcotest.int "ran once" 1 !calls;
  check Alcotest.bool "job resources released before settlement" true !released;
  check string_ "completed when the call returned" "completed" (read_disk_status ~base_path task_id);
  check bool_ "a finished task leaves no lock file" false
    (Sys.file_exists
       (Filename.chop_suffix (record_file ~base_path task_id) ".json" ^ ".lock"))

let test_a_raising_call_is_recorded_as_failed () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let settled, set_settled = Eio.Promise.create () in
  let response =
    R.start ~on_settled:(Eio.Promise.resolve set_settled) ~sw ~base_path ~owner
      ~tool_name:"masc_keeper_msg" ~now:(fun () -> t0) ~id:(`Int 9)
      (fun _task_sw -> failwith "boom")
  in
  Eio.Promise.await settled;
  let task_id = started_task_id response in
  check string_ "failed" "failed" (read_disk_status ~base_path task_id);
  match (ok_or_fail (S.get ~base_path ~owner task_id)).status with
  | S.Failed { code; _ } -> check Alcotest.int "internal error" (-32603) code
  | S.Completed _ | S.Working -> Alcotest.fail "a raising call must leave an error result"

let test_a_cancel_during_the_call_keeps_its_result () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let release, set_release = Eio.Promise.create () in
  let settled, set_settled = Eio.Promise.create () in
  let response =
    R.start ~on_settled:(Eio.Promise.resolve set_settled) ~sw ~base_path ~owner
      ~tool_name:"masc_keeper_msg" ~now:(fun () -> t0) ~id:(`Int 9)
      (fun _task_sw ->
        Eio.Promise.await release;
        `Assoc [ "result", `Assoc [] ])
  in
  let task_id = started_task_id response in
  ignore (ok_or_fail (S.request_cancel ~base_path ~owner ~task_id ~now:t1));
  Eio.Promise.resolve set_release ();
  Eio.Promise.await settled;
  check string_ "the call's own result" "completed" (read_disk_status ~base_path task_id)

let test_worker_cancellation_is_recorded () =
  with_base @@ fun base_path ->
  let response =
    Eio.Switch.run @@ fun sw ->
    R.start ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:(fun () -> t0)
      ~id:(`Int 9) (fun _task_sw -> raise (Eio.Cancel.Cancelled Exit))
  in
  let task_id = started_task_id response in
  check string_ "worker cancellation is terminal" "failed"
    (read_disk_status ~base_path task_id)

let test_shutdown_before_worker_starts_is_recorded () =
  with_base @@ fun base_path ->
  let task_id = ref None in
  (match
     Eio.Switch.run (fun sw ->
       let response =
         R.start ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg" ~now:(fun () -> t0)
           ~id:(`Int 9) (fun _task_sw -> Alcotest.fail "worker ran after shutdown")
       in
       task_id := Some (started_task_id response);
       Eio.Switch.fail sw Exit)
   with
   | () -> Alcotest.fail "expected server switch failure"
   | exception Exit -> ());
  match !task_id with
  | Some task_id ->
    check string_ "shutdown is terminal" "failed" (read_disk_status ~base_path task_id)
  | None -> Alcotest.fail "expected a persisted task"

(* --- the work lock --------------------------------------------------------- *)

let lock_file ~base_path task_id =
  Filename.chop_suffix (record_file ~base_path task_id) ".json" ^ ".lock"

let permissions path = (Unix.stat path).Unix.st_perm land 0o777
let poll ~base_path task_id = S.poll ~base_path ~owner ~now:t2 task_id

let check_abandoned ~base_path task_id =
  let r = ok_or_fail (poll ~base_path task_id) in
  check yojson "the poll answers that the result is lost"
    (`Assoc
        [ "code", `Int (-32603)
        ; "message", `String "The server could not record a result. The work may have run."
        ])
    (member "error" (task_json r));
  check string_ "and records it" "failed" (read_disk_status ~base_path task_id);
  check bool_ "the lock file is gone" false (Sys.file_exists (lock_file ~base_path task_id))

let test_a_working_task_nobody_holds_becomes_failed () =
  with_base @@ fun base_path ->
  let task_id =
    Eio.Switch.run @@ fun sw ->
    let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
    check Alcotest.int "record is private" 0o600
      (permissions (record_file ~base_path r.task_id));
    check Alcotest.int "lock file is private" 0o600
      (permissions (lock_file ~base_path r.task_id));
    check string_ "held: still working" "working"
      (S.status_wire_name (ok_or_fail (poll ~base_path r.task_id)).status);
    check string_ "a stranger's poll learns nothing" "not_found"
      (error_name (S.poll ~base_path ~owner:stranger ~now:t2 r.task_id));
    r.task_id
  in
  check string_ "nothing changed before a poll" "working" (read_disk_status ~base_path task_id);
  check_abandoned ~base_path task_id

let test_a_missing_lock_file_reads_as_released () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
  Unix.unlink (lock_file ~base_path r.task_id);
  check_abandoned ~base_path r.task_id

let test_a_failed_check_changes_nothing () =
  with_base @@ fun base_path ->
  let task_id =
    Eio.Switch.run @@ fun sw ->
    (ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0)).task_id
  in
  let unanswered label =
    check (Alcotest.option Alcotest.int) label (Some (-32603))
      (error_code (call ~base_path M.Get (task_param task_id)));
    check string_ (label ^ ": still working") "working" (read_disk_status ~base_path task_id)
  in
  let lock_path = lock_file ~base_path task_id in
  Unix.chmod lock_path 0o644;
  unanswered "the lock cannot be opened";
  Unix.chmod lock_path 0o600;
  let records_lock = Filename.concat (Filename.dirname lock_path) ".records.lock" in
  Unix.unlink records_lock;
  Unix.mkdir records_lock 0o700;
  unanswered "failed cannot be written";
  Unix.rmdir records_lock;
  check_abandoned ~base_path task_id

let test_an_outcome_that_was_not_written_becomes_failed () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let records_lock =
    Filename.concat (Filename.dirname (record_file ~base_path "x")) ".records.lock"
  in
  let settled, set_settled = Eio.Promise.create () in
  let response =
    R.start ~on_settled:(Eio.Promise.resolve set_settled) ~sw ~base_path ~owner
      ~tool_name:"masc_keeper_msg" ~now:(fun () -> t0) ~id:(`Int 9)
      (fun _task_sw ->
        (* Writing the outcome needs this lock, and a directory cannot be one. *)
        Unix.unlink records_lock;
        Unix.mkdir records_lock 0o700;
        `Assoc [ "result", `Assoc [] ])
  in
  let task_id = started_task_id response in
  Eio.Promise.await settled;
  Unix.rmdir records_lock;
  check string_ "the outcome is missing" "working" (read_disk_status ~base_path task_id);
  check_abandoned ~base_path task_id

let worker_fixture ~base_path =
  Eio.Switch.run @@ fun sw ->
  let r = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
  print_endline r.task_id;
  Eio.Fiber.await_cancel ()

let test_another_process_works_until_it_dies env () =
  with_base @@ fun base_path ->
  let manager = Eio.Stdenv.process_mgr env in
  Eio.Switch.run @@ fun sw ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. @@ fun () ->
  let input, output = Eio.Process.pipe ~sw manager in
  let exe = Unix.realpath Sys.executable_name in
  let worker =
    Eio.Process.spawn ~sw manager ~stdout:output [ exe; "--worker-fixture"; base_path ]
  in
  Eio.Flow.close output;
  let task_id = Eio.Buf_read.line (Eio.Buf_read.of_flow ~max_size:256 input) in
  check string_ "working while the other process lives" "working"
    (S.status_wire_name (ok_or_fail (poll ~base_path task_id)).status);
  Eio.Process.signal worker Sys.sigkill;
  (match Eio.Process.await worker with
   | `Signaled _ -> ()
   | `Exited code -> Alcotest.failf "worker exited with %d before it was killed" code);
  check_abandoned ~base_path task_id

let completion_fixture ~base_path ~task_id =
  let lock_observed = Atomic.make false in
  Atomic.set File_lock_eio.on_lock_attempt_fn
    (fun ~caller:_ ~retries:_ ~elapsed_s:_ ~outcome:_ -> Atomic.set lock_observed true);
  print_endline "transition ready";
  S.transition ~base_path ~task_id ~now:t2 (S.Completed (`Assoc []))
  |> error_name
  |> print_endline;
  print_endline (string_of_bool (Atomic.get lock_observed))

let test_two_writers_share_a_process_lock env () =
  with_base @@ fun base_path ->
  Eio.Switch.run @@ fun sw ->
  let record = ok_or_fail (S.create ~sw ~base_path ~owner ~tool_name:"masc_verify" ~now:t0) in
  let task_id = record.task_id in
  let path = record_file ~base_path task_id in
  let lock_path = Filename.concat (Filename.dirname path) ".records.lock" in
  let manager = Eio.Stdenv.process_mgr env in
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 10. @@ fun () ->
  let input, output = Eio.Process.pipe ~sw manager in
  let lines = Eio.Buf_read.of_flow ~max_size:256 input in
  let fixture =
    File_lock_eio.with_durable_lock_observed ~lock_path (fun () ->
      let exe = Unix.realpath Sys.executable_name in
      let worker =
        Eio.Process.spawn ~sw manager ~stdout:output
          [exe; "--completion-fixture"; base_path; task_id]
      in
      Eio.Flow.close output;
      check string_ "separate executor is about to settle" "transition ready"
        (Eio.Buf_read.line lines);
      let early =
        Eio.Time.with_timeout clock 0.25 (fun () -> Ok (Eio.Buf_read.line lines))
      in
      check bool_ "executor waits while another process holds the lock" true
        (Result.is_error early);
      (* Model another writer that settles the task inside the transaction. *)
      (match Yojson.Safe.from_file path with
       | `Assoc fields ->
         let fields =
           ( "status"
           , `Assoc
               [ "kind", `String "failed"; "code", `Int (-32603); "message", `String "first" ] )
           :: List.remove_assoc "status" fields
         in
         (match Fs_compat.save_file_atomic_strict path (Yojson.Safe.to_string (`Assoc fields)) with
          | Ok () -> ()
          | Error reason -> Alcotest.fail reason)
       | _ -> Alcotest.fail "fixture record is not an object");
      worker)
  in
  let worker =
    match fixture with
    | File_lock_eio.Body_completed { value; release_error = None } -> value
    | Body_completed { release_error = Some error; _ } | Lock_not_acquired error ->
      Alcotest.fail (File_lock_eio.durable_lock_error_to_string error)
  in
  check string_ "executor refuses to overwrite a committed outcome" "already_terminal"
    (Eio.Buf_read.line lines);
  check string_ "executor reached the process lock" "true" (Eio.Buf_read.line lines);
  Eio.Process.await_exn worker;
  check string_ "persisted winner" "failed" (read_disk_status ~base_path task_id)

let run_suite env =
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
      , [ Alcotest.test_case "a finished task carries its outcome" `Quick
            test_a_finished_task_carries_its_outcome
        ; Alcotest.test_case "a terminal status never moves" `Quick
            test_a_terminal_status_never_moves
        ; Alcotest.test_case "a cancel request keeps the real result" `Quick
            test_a_cancel_request_keeps_the_real_result
        ; Alcotest.test_case "two writers serialize across processes" `Quick
            (test_two_writers_share_a_process_lock env)
        ] )
    ; ( "work lock"
      , [ Alcotest.test_case "a working task nobody holds becomes failed" `Quick
            test_a_working_task_nobody_holds_becomes_failed
        ; Alcotest.test_case "a missing lock file reads as released" `Quick
            test_a_missing_lock_file_reads_as_released
        ; Alcotest.test_case "a failed check changes nothing" `Quick
            test_a_failed_check_changes_nothing
        ; Alcotest.test_case "an outcome that was not written becomes failed" `Quick
            test_an_outcome_that_was_not_written_becomes_failed
        ; Alcotest.test_case "another process works until it dies" `Quick
            (test_another_process_works_until_it_dies env)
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
        ; Alcotest.test_case "tasks/update and tasks/cancel only acknowledge" `Quick
            test_update_and_cancel_only_acknowledge
        ; Alcotest.test_case "the extension must be declared on the request" `Quick
            test_the_extension_must_be_declared_on_the_request
        ; Alcotest.test_case "bad requests are invalid params" `Quick
            test_bad_requests_are_invalid_params
        ] )
    ; ( "runner"
      , [ Alcotest.test_case "worker cancellation is recorded" `Quick
            test_worker_cancellation_is_recorded
        ; Alcotest.test_case "shutdown before worker starts is recorded" `Quick
            test_shutdown_before_worker_starts_is_recorded
        ; Alcotest.test_case "a response becomes a terminal status" `Quick
            test_a_response_becomes_a_terminal_status
        ; Alcotest.test_case "start answers before the call finishes" `Quick
            test_start_answers_before_the_call_finishes
        ; Alcotest.test_case "a raising call is recorded as failed" `Quick
            test_a_raising_call_is_recorded_as_failed
        ; Alcotest.test_case "a cancel during the call keeps its result" `Quick
            test_a_cancel_during_the_call_keeps_its_result
        ] )
    ]

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  match Array.to_list Sys.argv with
  | [_; "--completion-fixture"; base_path; task_id] ->
    completion_fixture ~base_path ~task_id
  | [_; "--worker-fixture"; base_path] -> worker_fixture ~base_path
  | _ -> run_suite env
