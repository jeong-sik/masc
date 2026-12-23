open Alcotest
module Async = Masc.Keeper_msg_async

let () = Mirage_crypto_rng_unix.use_default ()
let caller = "durable-inventory-test"

let rec rm_rf path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path
    |> Array.iter (fun name -> rm_rf (Filename.concat path name));
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let with_temp_base prefix f =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  Fun.protect ~finally:(fun () -> rm_rf path) (fun () -> f path)
;;

let accepted_request_id = function
  | Ok request_id -> request_id
  | Error error -> fail (Async.submit_error_to_json error |> Yojson.Safe.to_string)
;;

let answer body : Async.answer =
  { disposition = Tool_result.Completed (); output = `String body }
;;

(* The receipts of these runs are written nowhere. *)
let submit ~request_context ~sw ~base_path ~keeper_name f =
  Async.submit
    ~request_context
    ~tell:(fun _ -> Ok ())
    ~wake:ignore
    ~background_sw:sw
    ~base_path
    ~caller
    ~keeper_name
    ~f:(fun ~request_id:_ _request_sw -> f ())
    ()
;;

let record_dir = function
  | Some path -> Filename.dirname path
  | None -> fail "safe request id did not produce an active record path"
;;

let active_dir ~base_path =
  Async.For_testing.active_record_path ~base_path ~request_id:"record"
  |> record_dir
;;

let terminal_path ~base_path ~request_id =
  match Async.For_testing.terminal_record_path ~base_path ~request_id with
  | Some path -> path
  | None -> fail "safe request id did not produce a terminal path"
;;

let test_reads_disk_only_entry () =
  with_temp_base "keeper-msg-durable-inventory-" (fun base_path ->
    Eio_main.run
    @@ fun _env ->
    Eio.Switch.run
    @@ fun sw ->
    let started, resolve_started = Eio.Promise.create () in
    let release, resolve_release = Eio.Promise.create () in
    let module Channel = Keeper_continuation_channel in
    let route =
      Channel.slack ~sender_team_id:(Some "T") ~team_id:(Some "T")
        ~channel_id:"C" ~thread_ts:None ~user_id:"U"
      |> Result.get_ok
      |> fun channel ->
      Channel.with_slack_registration channel (String.make 64 'a') |> Result.get_ok
    in
    let arguments = `Assoc [ "registration", `String "user data" ] in
    let request_context =
      [ "execute_background",
        `Assoc [ "arguments", arguments; "origin", Channel.to_yojson route ] ]
    in
    let request_id =
      submit ~request_context ~sw ~base_path ~keeper_name:"inventory-keeper" (fun () ->
        Eio.Promise.resolve resolve_started ();
        Eio.Promise.await release;
        answer "done")
      |> accepted_request_id
    in
    Eio.Promise.await started;
    let ownership entry = Async.worker_ownership_resolver ~base_path [ entry ] entry in
    (match Async.read_durable_active_inventory ~base_path with
     | Ok { entries = [ entry ]; record_errors = [] } ->
       check bool "current process owns worker" true (ownership entry = Async.Runtime_owned)
     | Ok _ | Error _ -> fail "expected the one submitted request");
    Async.For_testing.clear ();
    (match Async.read_durable_active_inventory ~base_path with
     | Ok { entries = [ entry ]; record_errors = [] } ->
       let member = Yojson.Safe.Util.member in
       let stored =
         `Assoc (Option.get entry.request_context)
         |> member "execute_background" |> member "origin"
         |> Channel.of_yojson |> Result.get_ok
       in
       check bool "private record preserves the registered route" true
         (Channel.same_route route stored);
       check string "exact request id" request_id entry.request_id;
       check string "exact keeper" "inventory-keeper"
         (Keeper_id.Keeper_name.to_string entry.keeper_name);
       check bool "exact running status" true (entry.state = Async.Running);
       check bool "disk row does not invent worker ownership" true
         (ownership entry = Async.Disk_only_ownership_unknown)
     | Ok _ -> fail "expected one exact active entry"
     | Error _ -> fail "durable active inventory read was rejected");
    Eio.Promise.resolve resolve_release ();
    Eio.Fiber.yield ())
;;

let await_closed ~clock ~base_path request_id =
  let rec sample () =
    match Async.load_canonical_request ~base_path ~caller request_id with
    | Async.Found (Closed _) -> ()
    | Async.Found (Open _) | Async.Absent | Async.Unreadable _ | Async.Rejected _ ->
      Eio.Time.sleep clock 0.01;
      sample ()
  in
  Eio.Time.with_timeout_exn clock 10. sample
;;

let closed_request ~clock ~base_path ~sw ~request_context =
  let request_id =
    submit ~request_context ~sw ~base_path ~keeper_name:"context-keeper" (fun () ->
      answer "done")
    |> accepted_request_id
  in
  await_closed ~clock ~base_path request_id;
  request_id
;;

let record_fields = function
  | `Assoc fields -> fields
  | _ -> fail "durable request record is not an object"
;;

let rewrite_request_context request_context json =
  `Assoc
    (List.map
       (fun (name, value) ->
          if String.equal name "request_context"
          then name, request_context
          else name, value)
       (record_fields json))
;;

let test_an_end_record_is_not_an_open_run () =
  with_temp_base "keeper-msg-durable-inventory-terminal-" (fun base_path ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let request_id =
      closed_request ~clock:(Eio.Stdenv.clock env) ~base_path ~sw ~request_context:[]
    in
    (match Async.read_durable_active_inventory ~base_path with
     | Ok { entries = []; record_errors = [] } -> ()
     | Ok _ -> fail "a closed run is still in the inventory"
     | Error _ -> fail "terminal-only durable inventory read was rejected");
    Fs_compat.save_file
      (Filename.concat (active_dir ~base_path) (request_id ^ ".json"))
      (Fs_compat.load_file (terminal_path ~base_path ~request_id));
    match Async.read_durable_active_inventory ~base_path with
    | Ok
        { entries = []
        ; record_errors =
            [ { request_id = Some misplaced; kind = Async.Record_unreadable _; _ } ]
        } when String.equal misplaced request_id -> ()
    | Ok _ -> fail "an end record was read as an open run"
    | Error _ -> fail "a misplaced record rejected the whole inventory")
;;

(* Both records of a run say the same about it. An end that says something else
   is not the end of this run, so nobody is told of it. *)
let test_the_end_of_another_run_settles_nothing () =
  with_temp_base "keeper-msg-context-conflict-" (fun base_path ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let request_id =
      closed_request
        ~clock:(Eio.Stdenv.clock env)
        ~base_path
        ~sw
        ~request_context:
          [ "mission_id", `String "mission-a"
          ; "origin_run_id", `String "origin-run"
          ]
    in
    let active_path = Filename.concat (active_dir ~base_path) (request_id ^ ".json") in
    let open_again ~mission_id =
      let fields =
        Yojson.Safe.from_file (terminal_path ~base_path ~request_id)
        |> rewrite_request_context
             (`Assoc
                [ "origin_run_id", `String "origin-run"
                ; "mission_id", `String mission_id
                ])
        |> record_fields
        |> List.filter_map (fun (name, value) ->
          match name with
          | "completed_at" | "ok" | "body" -> None
          | "status" -> Some (name, `String "running")
          | _ -> Some (name, value))
      in
      Yojson.Safe.to_file active_path (`Assoc fields)
    in
    let told = ref 0 in
    let settle () =
      Async.settle_open_runs ~base_path ~tell:(fun _ ->
        incr told;
        Ok ())
    in
    open_again ~mission_id:"mission-a";
    check int "the order of the fields changes no run" 1 (settle ()).answered;
    check int "its end is told" 1 !told;
    check bool "and it is closed" false (Sys.file_exists active_path);
    open_again ~mission_id:"mission-b";
    (match (settle ()).record_errors with
     | [ { error = Async.End_record_unreadable _; _ } ] -> ()
     | _ -> fail "the end of another run settled this one");
    check int "nothing is told of it" 1 !told;
    check bool "and it stays open" true (Sys.file_exists active_path))
;;

let test_duplicate_request_context_is_rejected_at_submit_and_decode () =
  with_temp_base "keeper-msg-context-duplicates-" (fun base_path ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let worker_ran = ref false in
    (match
       submit
         ~request_context:
           [ "mission_id", `String "mission-a"
           ; "mission_id", `String "mission-b"
           ]
         ~sw
         ~base_path
         ~keeper_name:"context-keeper"
         (fun () ->
            worker_ran := true;
            answer "unexpected")
     with
     | Error (Async.Submit_invalid_request_context _) -> ()
     | Error error ->
       failf
         "wrong duplicate-context rejection: %s"
         (Async.submit_error_to_json error |> Yojson.Safe.to_string)
     | Ok _ -> fail "duplicate request context was accepted");
    check bool "invalid context starts no worker" false !worker_ran;
    let request_id =
      closed_request
        ~clock:(Eio.Stdenv.clock env)
        ~base_path
        ~sw
        ~request_context:[ "mission_id", `String "mission-a" ]
    in
    let terminal_path = terminal_path ~base_path ~request_id in
    let duplicate_context =
      `Assoc
        [ "mission_id", `String "mission-a"
        ; "mission_id", `String "mission-b"
        ]
    in
    Yojson.Safe.from_file terminal_path
    |> rewrite_request_context duplicate_context
    |> Yojson.Safe.to_file terminal_path;
    match Async.load_canonical_request ~base_path ~caller request_id with
    | Async.Unreadable _ -> ()
    | Async.Found _ -> fail "persisted duplicate request context was decoded"
    | Async.Absent -> fail "persisted duplicate request context disappeared"
    | Async.Rejected _ -> fail "persisted duplicate request context was access-rejected")
;;

let test_non_json_numbers_are_rejected_at_submit_and_decode () =
  with_temp_base "keeper-msg-context-numbers-" (fun base_path ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let worker_runs = ref 0 in
    let invalid_values =
      [ `Intlit "not-a-number"; `Float Float.nan; `Float Float.infinity ]
    in
    List.iter
      (fun invalid_value ->
         match
           submit
             ~request_context:[ "invalid_number", invalid_value ]
             ~sw
             ~base_path
             ~keeper_name:"context-keeper"
             (fun () ->
                incr worker_runs;
                answer "unexpected")
         with
         | Error (Async.Submit_invalid_request_context _) -> ()
         | Error error ->
           failf
             "wrong non-JSON number rejection: %s"
             (Async.submit_error_to_json error |> Yojson.Safe.to_string)
         | Ok _ -> fail "non-JSON request context number was accepted")
      invalid_values;
    check int "invalid numbers start no worker" 0 !worker_runs;
    let request_id =
      closed_request
        ~clock:(Eio.Stdenv.clock env)
        ~base_path
        ~sw
        ~request_context:[ "valid_large_integer", `Intlit "9223372036854775808" ]
    in
    let terminal_path = terminal_path ~base_path ~request_id in
    Yojson.Safe.from_file terminal_path
    |> rewrite_request_context (`Assoc [ "invalid_number", `Intlit "not-a-number" ])
    |> Yojson.Safe.to_file terminal_path;
    match Async.load_canonical_request ~base_path ~caller request_id with
    | Async.Unreadable _ -> ()
    | Async.Found _ -> fail "persisted non-JSON request context number was decoded"
    | Async.Absent -> fail "persisted non-JSON request context number disappeared"
    | Async.Rejected _ ->
      fail "persisted non-JSON request context number was access-rejected")
;;

let error_kind_by_basename errors basename =
  errors
  |> List.find_map (fun (error : Async.active_inventory_record_error) ->
    if String.equal (Filename.basename error.path) basename
    then Some error.kind
    else None)
;;

let test_reports_malformed_link_non_file_and_name () =
  with_temp_base "keeper-msg-durable-inventory-errors-" (fun base_path ->
    let dir = active_dir ~base_path in
    Fs_compat.mkdir_p dir;
    Fs_compat.save_file (Filename.concat dir "malformed.json") "{";
    Unix.symlink "malformed.json" (Filename.concat dir "link.json");
    Unix.mkdir (Filename.concat dir "directory.json") 0o755;
    Fs_compat.save_file (Filename.concat dir "undeclared.txt") "{}";
    match Async.read_durable_active_inventory ~base_path with
    | Error _ -> fail "record-local failures rejected the whole inventory"
    | Ok { entries; record_errors } ->
      check int "no malformed entry fabricated" 0 (List.length entries);
      check (list string) "record errors have exact path order"
        [ "directory.json"; "link.json"; "malformed.json"; "undeclared.txt" ]
        (List.map
           (fun (error : Async.active_inventory_record_error) ->
              Filename.basename error.path)
           record_errors);
      (match error_kind_by_basename record_errors "malformed.json" with
       | Some (Async.Record_unreadable _) -> ()
       | _ -> fail "malformed JSON was not a typed unreadable record");
      (match error_kind_by_basename record_errors "link.json" with
       | Some (Async.Record_not_regular Unix.S_LNK) -> ()
       | _ -> fail "symbolic link was not reported explicitly");
      (match error_kind_by_basename record_errors "directory.json" with
       | Some (Async.Record_not_regular Unix.S_DIR) -> ()
       | _ -> fail "directory child was not reported explicitly");
      (match error_kind_by_basename record_errors "undeclared.txt" with
       | Some Async.Invalid_record_name -> ()
       | _ -> fail "undeclared record name was not reported explicitly"))
;;

let test_missing_partition_is_empty () =
  with_temp_base "keeper-msg-durable-inventory-empty-" (fun base_path ->
    Eio_main.run
    @@ fun _env ->
    (match Async.read_durable_active_inventory ~base_path with
     | Ok { entries = []; record_errors = [] } -> ()
     | Ok _ -> fail "missing active partition was not empty"
     | Error _ -> fail "missing active partition was rejected");
    let recovery =
      Server_bootstrap_maintenance.recover_keeper_msg_requests_on_startup ~base_path
    in
    check int "startup recovery finds no run that was cut off" 0 recovery.Async.cut_off)
;;

let quick name f = test_case name `Quick f

let () =
  run
    "keeper_msg_async durable active inventory"
    [ ( "read"
      , [ quick "reads disk-only exact entry" test_reads_disk_only_entry
        ; quick "an end record is not an open run" test_an_end_record_is_not_an_open_run
        ; quick
            "reports malformed and non-regular children"
            test_reports_malformed_link_non_file_and_name
        ; quick
            "the end of another run settles nothing"
            test_the_end_of_another_run_settles_nothing
        ; quick
            "duplicate context rejects submit and durable decode"
            test_duplicate_request_context_is_rejected_at_submit_and_decode
        ; quick
            "non-JSON numbers reject submit and durable decode"
            test_non_json_numbers_are_rejected_at_submit_and_decode
        ; quick "missing active partition is empty" test_missing_partition_is_empty
        ] )
    ]
