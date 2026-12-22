(* MSX HTTP control routes.
   Tests press, checkpoint, carts and load HTTP route endpoints
   and responses under a real loaded machine. Machine spectating is
   handled via GET /api/v1/lane-addons/live. *)

open Alcotest
module Lane = Msx_lane
module Route = Server_routes_http_routes_msx

let unwatched_config =
  lazy (Masc.Workspace.default_config (Filename.temp_dir "msx-press-route-" ""))
;;

let member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let with_tick_machine f =
  let dir = Filename.temp_dir "msx-tick-route-" "" in
  Fun.protect
    ~finally:(fun () ->
      Msx_lane.install_activity_observer None;
      (match Lane.eject () with
       | Ok () | Error Lane.No_machine -> ()
       | Error e -> fail (Lane.error_to_string e));
      Array.iter
        (fun name -> Sys.remove (Filename.concat dir name))
        (Sys.readdir dir);
      Unix.rmdir dir)
    (fun () ->
      Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      (match
         Lane.For_testing.load_bare_machine
           ~ledger_dir:dir
       with
       | Ok _ -> ()
       | Error e -> fail (Lane.error_to_string e));
      f ())
;;

let with_attached_worker f =
  let base_path = Filename.temp_dir "msx-worker-routes-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Eio_main.run (fun env ->
      let previous_runtime = Runtime.For_testing.snapshot () in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:(fun () ->
        Runtime.For_testing.restore previous_runtime;
        Fs_compat.clear_fs ()) (fun () ->
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
          Eio.Switch.run (fun sw ->
            Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              let runtime_path = Filename.concat base_path "runtime.toml" in
              Out_channel.with_open_bin runtime_path (fun channel -> output_string channel {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]
[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
|});
              (match Runtime.init_default ~config_path:runtime_path with
               | Ok () -> () | Error detail -> fail detail);
              Masc.Lane_addon_runtime.For_testing.reset ();
              Machine_worker_fixture.with_msx ~clock:(Eio.Stdenv.clock env) ~sw ~base_path
                (fun ~invoke:_ ~detach ->
                  let value = f ~config:(Masc.Workspace.default_config base_path) ~env ~sw in
                  detach (); value)))))))
;;

let require_ok = function
  | Ok value -> value
  | Error e -> fail (Lane.error_to_string e)
;;

let current_frame_number () =
  match Lane.frame () with
  | Some f -> f.number
  | None -> fail "missing current frame"
;;

(* With no attached worker, a press and the inventory read both answer with
   the code that says no worker took the call, and the local machine is left
   as it was. *)
let test_missing_worker_refuses_without_local_fallback () =
  with_tick_machine (fun () ->
    let before = current_frame_number () in
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      let status, body =
        Route.press_response ~config:(Lazy.force unwatched_config) ~who:"unit-presser"
          ~body:{|{"keys":["space"]}|}
      in
      check
        bool
        "missing attached worker cannot fall back to host mutation"
        true
        (status = `Service_unavailable);
      check bool "and says no worker took the call" true
        (match Msx_wire.decode body with
         | Ok {Msx_wire.code = Some Msx_wire.Worker_unavailable; _} -> true
         | Ok _ | Error _ -> false);
      check bool "the inventory read says the same when no worker is attached" true
        (match Route.carts_response ~config:(Lazy.force unwatched_config) with
         | `Service_unavailable, body ->
             (match Msx_wire.decode body with
              | Ok {Msx_wire.code = Some Msx_wire.Worker_unavailable; _} -> true
              | Ok _ | Error _ -> false)
         | _ -> false);
      check
        int
        "missing attached worker preserves the local machine"
        before
        (current_frame_number ())))
;;

(* Two worker failures share HTTP 503 and differ in what they allow: nothing
   was dispatched, or the call was dispatched and its result was lost. The
   terminal tells them apart by code alone. *)
let test_503_codes_separate_unavailable_from_outcome_unknown () =
  let answer error =
    let status, body = Route.call_error_answer error in
    status, Result.get_ok (Msx_wire.decode body) in
  List.iter (fun (label, error, expected) ->
    let status, refusal = answer error in
    check bool (label ^ " is 503") true (status = `Service_unavailable);
    check bool (label ^ " is told apart by code") true (refusal.Msx_wire.code = Some expected))
    ["no attached worker", Masc.Lane_addon_runtime.Unavailable "No attached shared Add-on provides masc_msx_step",
       Msx_wire.Worker_unavailable;
     "control port unavailable",
       Masc.Lane_addon_runtime.Host_refusal (Lane_addon_call_context.Unavailable "control port closed"),
       Msx_wire.Worker_unavailable;
     "result lost after dispatch", Masc.Lane_addon_runtime.Outcome_unknown "transport closed",
       Msx_wire.Outcome_unknown]

let test_checkpoint_receipt_lifecycle () =
  let module Receipt = Server_msx_checkpoint_receipt in
  let directory = Filename.temp_dir "msx-receipt-" "" in
  let path = Filename.concat directory "operations.sqlite3" in
  let get = function Ok value -> value | Error error -> fail (Receipt.error_to_string error) in
  let id = match Keeper_operation_id.of_string "checkpoint-test-1" with
    | Ok value -> value | Error detail -> fail detail in
  let binding : Receipt.binding = {operation_id=id;action=Save;slot="quick"} in
  Fun.protect ~finally:(fun () ->
    Array.iter (fun name -> Sys.remove (Filename.concat directory name)) (Sys.readdir directory);
    Unix.rmdir directory) (fun () ->
    check bool "missing does not create a store" true (get (Receipt.inspect ~path binding) = None);
    check bool "missing remains missing" false (Sys.file_exists path);
    check bool "first registration accepted" true
      (get (Receipt.admit ~path ~epoch:"server-a" binding) = Receipt.Accepted);
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
      check bool "pending binding cannot be rewritten" false
        (Sqlite3.Rc.is_success (Sqlite3.exec db "UPDATE receipts SET slot='other' WHERE operation_id='checkpoint-test-1'")));
    check bool "repeated registration does not replay" true
      (match get (Receipt.admit ~path ~epoch:"server-a" binding) with
       | Existing {state=Pending;epoch="server-a";_} -> true | _ -> false);
    check bool "different slot cannot reuse identity" true
      (Receipt.admit ~path ~epoch:"server-a" {binding with slot="other"} = Error Receipt.Binding_conflict);
    check bool "replacement process cannot settle prior request" true
      (Result.is_error (Receipt.settle ~path ~epoch:"server-b" binding (Refused "not ours")));
    check bool "prior pending remains unknown after restart" true
      (match get (Receipt.inspect ~path binding) with Some {state=Pending;epoch="server-a";_} -> true | _ -> false);
    let completed : Receipt.completion = {
      mark={count=3;incarnation="installed-history"};
      checkpoint_sha256=String.make 64 'a'} in
    get (Receipt.settle ~path ~epoch:"server-a" binding (Committed completed));
    check bool "closed and reopened read retains completion evidence" true
      (match get (Receipt.inspect ~path binding) with
       | Some {state=Committed observed;_} -> observed=completed | _ -> false);
    check bool "terminal cannot be rewritten" true
      (Result.is_error (Receipt.settle ~path ~epoch:"server-a" binding (Unknown "late error")));
    check bool "terminal replay returns existing receipt" true
      (match get (Receipt.admit ~path ~epoch:"server-b" binding) with
       | Existing {state=Committed observed;epoch="server-a";_} -> observed=completed | _ -> false))
;;

let test_checkpoint_terminal_store_failure_can_be_recovered () =
  let module Receipt = Server_msx_checkpoint_receipt in
  let directory = Filename.temp_dir "msx-receipt-recovery-" "" in
  let path = Filename.concat directory "operations.sqlite3" in
  let get = function Ok value -> value | Error error -> fail (Receipt.error_to_string error) in
  let operation_id = match Keeper_operation_id.of_string "checkpoint-recovery-1" with
    | Ok value -> value | Error detail -> fail detail in
  let binding : Receipt.binding = {operation_id; action=Restore; slot="quick"} in
  Fun.protect ~finally:(fun () ->
    Array.iter (fun name -> Sys.remove (Filename.concat directory name)) (Sys.readdir directory);
    Unix.rmdir directory) (fun () ->
    ignore (get (Receipt.admit ~path ~epoch:"server-a" binding));
    let completed : Receipt.completion =
      {mark={count=7;incarnation="restored-machine"}; checkpoint_sha256=String.make 64 'b'} in
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () ->
      ignore (Sqlite3.exec db "ROLLBACK"); ignore (Sqlite3.db_close db)) (fun () ->
      check bool "another writer holds the receipt database" true
        (Sqlite3.Rc.is_success (Sqlite3.exec db "BEGIN IMMEDIATE"));
      check bool "completed effect cannot yet persist its receipt" true
        (Result.is_error (Receipt.settle ~path ~epoch:"server-a" binding (Committed completed))));
    check bool "disk still has the admitted pending record" true
      (match get (Receipt.inspect ~path binding) with Some {state=Pending;_} -> true | _ -> false);
    get (Receipt.retry_settlement ~path ~epoch:"server-a" binding);
    check bool "receipt-only recovery commits the exact completed observation" true
      (match get (Receipt.inspect ~path binding) with
       | Some {state=Committed actual;_} -> actual=completed | _ -> false);
    get (Receipt.retry_settlement ~path ~epoch:"server-a" binding);
    check bool "a duplicate still cannot dispatch a second machine effect" true
      (match get (Receipt.admit ~path ~epoch:"server-a" binding) with
       | Existing {state=Committed actual;_} -> actual=completed | _ -> false))
;;

let test_checkpoint_settlement_notifies_possible_restore () =
  let module Receipt = Server_msx_checkpoint_receipt in
  let committed = Receipt.Committed {
    mark={count=1;incarnation="restored-machine"}; checkpoint_sha256=String.make 64 'a'} in
  List.iter (fun (label, restore, state, expected_notification) ->
    List.iter (fun persisted ->
      let calls = ref [] in
      let result = Route.settle_checkpoint_effect ~restore
        ~persist:(fun actual ->
          check bool (label ^ " persists exact effect evidence") true (actual=state);
          calls := "persist" :: !calls; persisted)
        ~notify:(fun () -> calls := "notify" :: !calls) state in
      check bool (label ^ " retains persistence result") true (result=persisted);
      check (list string) (label ^ " effect notification is independent of persistence")
        (if expected_notification then ["persist";"notify"] else ["persist"])
        (List.rev !calls)) [Ok (); Error "receipt store locked"])
    ["committed restore",true,committed,true;
     "possibly applied restore",true,Receipt.Unknown "worker raised after dispatch",true;
     "proven refused restore",true,Receipt.Refused "no machine",false;
     "committed save",false,committed,false;
     "unknown save",false,Receipt.Unknown "save worker failed",false];
  let original = ref None in
  let notification_result = Route.settle_checkpoint_effect ~restore:true
    ~persist:(fun state -> original:=Some state; Error "receipt store locked")
    ~notify:(fun () -> raise (Failure "observer unavailable")) committed in
  check bool "notification failure never replaces recorded effect evidence" true (!original=Some committed);
  check (result unit string) "both independent failures remain visible"
    (Error "receipt store locked; MSX restore observer notification failed: Failure(\"observer unavailable\")") notification_result
;;

let test_correlated_checkpoint_route () =
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env ~sw ->
      Fs_compat.mkdir_p (Masc.Workspace.masc_dir config);
      let expected = `Assoc ["base_path",`String (Unix.realpath config.base_path);
        "masc_root",`String (Unix.realpath (Masc.Workspace.masc_dir config))] in
      let fields id = ["operation_id",`String id;"slot",`String "quick";"expected_workspace",expected] in
      let body fields = Yojson.Safe.to_string (`Assoc fields) in
      let pool = Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Executor_pool_ref.For_testing.with_pool pool (fun () ->
        let read id action = Route.checkpoint_status_response ~config
          ~body:(body (("checkpoint",`String action)::fields id)) in
        let _, missing = read "never-seen" "save" in
        check bool "missing is unknown, never pre-effect proof" true (member "status" missing=Some (`String "unknown"));
        let _, saved = Route.checkpoint_response ~config ~restore:false ~body:(body (fields "save-1")) in
        check bool "save produces a committed receipt" true (member "status" saved=Some (`String "committed"));
        let slot_path = Filename.concat config.base_path ".masc/msx/saves/quick.json" in
        let info () = match Lane.checkpoint_info ~path:slot_path with Ok info -> info | Error error -> fail (Lane.error_to_string error) in
        let saved_digest = (info ()).sha256 in
        let receipt_db = Sqlite3.db_open ~mode:`NO_CREATE
          (Filename.concat config.base_path ".masc/msx/checkpoint-operations.sqlite3") in
        Fun.protect ~finally:(fun () ->
          ignore (Sqlite3.exec receipt_db "ROLLBACK"); ignore (Sqlite3.db_close receipt_db)) (fun () ->
          check bool "fixture holds receipt writer" true
            (Sqlite3.Rc.is_success (Sqlite3.exec receipt_db "BEGIN IMMEDIATE"));
          let _, unavailable = Route.checkpoint_response ~config ~restore:false ~body:(body (fields "save-1")) in
          check bool "unavailable duplicate lookup cannot invent refusal" true
            (member "status" unavailable=Some (`String "unknown")));
        ignore (Lane.step ~frames:1);
        let _, replay = Route.checkpoint_response ~config ~restore:false ~body:(body (fields "save-1")) in
        check bool "duplicate returns original committed receipt" true (member "status" replay=Some (`String "committed"));
        check string "duplicate never overwrites the slot" saved_digest (info ()).sha256;
        let _, restored = Route.checkpoint_response ~config ~restore:true ~body:(body (fields "restore-1")) in
        check bool "restore committed" true (member "status" restored=Some (`String "committed"));
        ignore (Lane.step ~frames:1);
        let _, current = read "restore-1" "restore" in
        check bool "later snapshot explicitly follows completion" true
          (member "live_relation" current=Some (`String "observed_after_completion"));
        check bool "receipt and frame share request workspace" true (member "workspace" current=Some expected);
        check bool "current frame accompanies known completion" true (Option.is_some (member "live" current));
        let _, wrong = Route.checkpoint_status_response ~config
          ~body:(body ["checkpoint",`String "restore";"operation_id",`String "restore-1";"slot",`String "quick"]) in
        check bool "unbound inspection cannot provide pixels" true (member "live" wrong=None))))
;;

(* A checkpoint the worker refuses before it takes effect settles as a proven
   refusal, so the next write is admitted without an offline acknowledgement.
   Each case runs the real worker and checks the settled receipt JSON. *)
let test_pre_effect_checkpoint_refusal_settles_refused () =
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env ~sw ->
      Fs_compat.mkdir_p (Masc.Workspace.masc_dir config);
      let masc_root = Unix.realpath (Masc.Workspace.masc_dir config) in
      let base_path = Unix.realpath config.base_path in
      let expected = `Assoc ["base_path",`String base_path;"masc_root",`String masc_root] in
      let pool = Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Executor_pool_ref.For_testing.with_pool pool (fun () ->
        let post ~restore id =
          let body = Yojson.Safe.to_string (`Assoc ["operation_id",`String id;
            "slot",`String "quick";"expected_workspace",expected]) in
          snd (Route.checkpoint_response ~config ~restore ~body) in
        let refuses label ~restore id =
          let receipt = post ~restore id in
          check (option string) (label ^ " settles as refused") (Some "refused")
            (match member "status" receipt with Some (`String s) -> Some s | _ -> None);
          check (option string) (label ^ " carries the pre-effect proof") (Some "proven_pre_effect")
            (match member "effect_disposition" receipt with Some (`String s) -> Some s | _ -> None);
          check bool (label ^ " names the reason") true
            (match member "message" receipt with
             | Some (`String s) -> String.trim s <> ""
             | Some _ | None -> false) in
        refuses "restore of a slot never saved" ~restore:true "restore-missing-slot";
        ignore (require_ok (Lane.eject ()));
        refuses "save with no machine" ~restore:false "save-without-machine";
        (* The server needs no offline acknowledgement afterwards. *)
        ignore (require_ok (Lane.For_testing.load_bare_machine
          ~ledger_dir:(Filename.concat config.base_path "ledger")));
        check (option string) "a later save is admitted" (Some "committed")
          (match member "status" (post ~restore:false "save-after-refusals") with
           | Some (`String s) -> Some s | _ -> None))))
;;

(* The other half of the settlement rule. A failure the worker cannot place
   before the effect is unknown, and an unknown receipt keeps the terminal's
   intent in force: the operator may not act again until the outcome is
   known. Here the lane's activity check, which restore runs first, raises
   something the lane never declares. The worker's boundary reports that as a
   runtime failure of unknown effect, and the receipt must settle as unknown,
   not refused. *)
let test_unexpected_worker_exception_settles_checkpoint_unknown () =
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env ~sw ->
      Fs_compat.mkdir_p (Masc.Workspace.masc_dir config);
      let masc_root = Unix.realpath (Masc.Workspace.masc_dir config) in
      let base_path = Unix.realpath config.base_path in
      let expected = `Assoc ["base_path",`String base_path;"masc_root",`String masc_root] in
      let pool = Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Executor_pool_ref.For_testing.with_pool pool (fun () ->
        let id = "restore-through-a-defect" in
        let body = Yojson.Safe.to_string (`Assoc ["operation_id",`String id;
          "slot",`String "quick";"expected_workspace",expected]) in
        Fun.protect
          ~finally:(fun () ->
            Msx_lane.install_activity_observer
              (Some (fun () -> Machine_configuration.Enabled)))
          (fun () ->
            Msx_lane.install_activity_observer
              (Some (fun () -> failwith "activity observer defect"));
            let receipt = snd (Route.checkpoint_response ~config ~restore:true ~body) in
            check (option string) "a failure of unknown effect settles as unknown"
              (Some "unknown")
              (match member "status" receipt with Some (`String s) -> Some s | _ -> None);
            check bool "and claims no pre-effect proof" true
              (member "effect_disposition" receipt = None);
            check bool "and carries a non-empty reason" true
              (match member "message" receipt with
               | Some (`String s) -> String.trim s <> ""
               | Some _ | None -> false)))))
;;

let ledger_whos () = List.map (fun (e : Lane.entry) -> e.who) (Lane.ledger ())

let test_press_rejects_wrong_types () =
  with_tick_machine (fun () ->
    let before = current_frame_number () in
    List.iter
      (fun (body, expected) ->
        let status, response =
          Route.press_response
            ~config:(Lazy.force unwatched_config)
            ~who:"unit-presser"
            ~body
        in
        check
          bool
          ("wrong type is a bad request: " ^ body)
          true
          (status = `Bad_request);
        check bool ("the refusal names the invalid field: " ^ body) true
          (match member "message" response with
           | Some (`String message) ->
               let length = String.length expected in
               let rec contains offset =
                 offset + length <= String.length message
                 && (String.sub message offset length = expected || contains (offset + 1)) in
               contains 0
           | _ -> false);
        check
          int
          ("nothing is pressed: " ^ body)
          before
          (current_frame_number ());
        check bool ("nothing reaches the ledger: " ^ body) true (ledger_whos () = []))
      [ {|{"keys":["space"],"hold_frames":"5"}|}, "hold_frames"
      ; {|{"keys":["space"],"hold_frames":0}|}, "hold_frames"
      ; {|{"keys":["space"],"frames":1.5}|}, "frames"
      ; {|{"keys":["space"],"frames":null}|}, "frames"
      ; {|{"keys":["space"],"sequence":1}|}, "sequence"
      ; {|{"keys":["space"],"sequence":"true"}|}, "sequence"
      ; {|{"keys":["space",1]}|}, "keys"
      ; {|{"keys":"space"}|}, "keys"
      ; {|{}|}, "keys"
      ; {|{"keys":[]}|}, "keys"
      ])
;;

(* A change names the workspace the terminal read. Another workspace on the
   same port is refused with 409 before any effect, a malformed precondition is
   a 400, and the matching one is accepted and stripped before the strict
   per-route decoders. *)
let test_changes_are_bound_to_the_expected_workspace () =
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env:_ ~sw:_ ->
    let base_path = config.Masc.Workspace.base_path in
    let masc_root = Masc.Workspace.masc_dir config in
    let expected ~base ~root =
      Printf.sprintf {|"expected_workspace":{"base_path":%S,"masc_root":%S}|} base root
    in
    let here = expected ~base:(Unix.realpath base_path) ~root:(Unix.realpath masc_root) in
    let elsewhere =
      let other = Filename.temp_dir "msx-other-workspace-" "" in
      expected ~base:(Unix.realpath other) ~root:(Unix.realpath other)
    in
    let relative = expected ~base:"relative/path" ~root:"relative/root" in
    let before = current_frame_number () in
    (* The routes answer with different status sets, so each is reduced to the
       two refusal statuses this test distinguishes before it is compared. *)
    let refusal = function
      | `Conflict -> `Conflict
      | `Bad_request -> `Bad_request
      | `OK | `Internal_server_error | `Service_unavailable -> `Other
    in
    let check_refused label status_expected (status, response) =
      check bool (label ^ ": status") true (refusal status = status_expected);
      check
        (option bool)
        (label ^ ": ok is false")
        (Some false)
        (match member "ok" response with Some (`Bool b) -> Some b | _ -> None)
    in
    List.iter
      (fun (label, precondition, status_expected) ->
        check_refused
          ("press " ^ label)
          status_expected
          (Route.press_response ~config ~who:"unit-presser"
             ~body:(Printf.sprintf {|{%s,"keys":["space"]}|} precondition));
        check_refused
          ("load " ^ label)
          status_expected
          (Route.load_response ~config ~agent_name:"unit-presser"
             ~body:(Printf.sprintf {|{%s,"cart":"game.rom"}|} precondition));
        check_refused
          ("save " ^ label)
          status_expected
          (Route.checkpoint_response ~config ~restore:false
             ~body:(Printf.sprintf {|{%s,"slot":"quick"}|} precondition));
        check_refused
          ("restore " ^ label)
          status_expected
          (Route.checkpoint_response ~config ~restore:true
             ~body:(Printf.sprintf {|{%s,"slot":"quick"}|} precondition)))
      [ "another workspace", elsewhere, `Conflict
      ; "a relative precondition", relative, `Bad_request
      ];
    check int "a refused change presses nothing" before (current_frame_number ());
    check bool "a refused change reaches no ledger" true (ledger_whos () = []);
    let status, _ =
      Route.press_response ~config ~who:"unit-presser"
        ~body:(Printf.sprintf {|{%s,"keys":["space"]}|} here)
    in
    check bool "the matching workspace is accepted" true (status = `OK);
    check bool "the accepted press advanced the machine" true (current_frame_number () > before)))
;;

(* The picture read after a change names the workspace it read. A server swapped
   onto the same port answers 409 instead of serving its picture. *)
let test_live_read_is_bound_to_the_expected_workspace () =
  let base_path = Filename.temp_dir "msx-live-bound-" "" in
  let config = Masc.Workspace.default_config base_path in
  let masc_root = Masc.Workspace.masc_dir config in
  (try Unix.mkdir masc_root 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let other = Filename.temp_dir "msx-live-other-" "" in
  let precondition = Server_routes_http_routes_lane_addons.live_workspace_precondition ~config in
  let fields = [ "source_kind", "msx_capture"; "since", "3" ] in
  let here =
    [ "expected_base_path", Unix.realpath base_path
    ; "expected_masc_root", Unix.realpath masc_root ] in
  let status = function
    | Ok _ -> `Served
    | Error (`Conflict, _) -> `Conflict
    | Error (`Bad_request, _) -> `Bad_request
  in
  check bool "no precondition leaves the query alone" true (precondition fields = Ok fields);
  check bool "this workspace is served with the fields removed" true
    (precondition (here @ fields) = Ok fields);
  check bool "another workspace is a conflict" true
    (status (precondition ([ "expected_base_path", Unix.realpath other
                           ; "expected_masc_root", Unix.realpath other ] @ fields))
     = `Conflict);
  check bool "one field alone is a bad request" true
    (status (precondition (("expected_base_path", Unix.realpath base_path) :: fields))
     = `Bad_request);
  check bool "a relative path is a bad request" true
    (status (precondition ([ "expected_base_path", "relative"; "expected_masc_root", "relative" ] @ fields))
     = `Bad_request)
;;

let test_press_defaults_and_identity () =
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env:_ ~sw:_ ->
    let before = current_frame_number () in
    let status, response =
      Route.press_response
        ~config
        ~who:"unit-presser"
        ~body:{|{"keys":["space"]}|}
    in
    check bool "a well-typed press succeeds" true (status = `OK);
    check
      (option bool)
      "ok is true"
      (Some true)
      (match member "ok" response with
       | Some (`Bool b) -> Some b
       | _ -> None);
    check
      int
      "absent frames means the named default"
      Route.press_default_step_frames
      (current_frame_number () - before);
    check
      bool
      "the edge is recorded under the caller's who"
      true
      (List.mem "unit-presser" (ledger_whos ()));
    let before = current_frame_number () in
    let status, _ =
      Route.press_response
        ~config
        ~who:"unit-presser"
        ~body:
          {|{"keys":["space","space"],"sequence":true,"hold_frames":1,"frames":2}|}
    in
    check bool "a typed sequence press succeeds" true (status = `OK);
    check
      int
      "a sequence advances frames per key"
      4
      (current_frame_number () - before);
    let status, _ =
      Route.press_response
        ~config
        ~who:"unit-presser"
        ~body:{|{"keys":["space"],"hold_frames":20}|}
    in
    check bool "the lane's own bounds still answer 400" true (status = `Bad_request)))
;;

let remove_tree path =
  let rec go path =
    if (Unix.lstat path).Unix.st_kind = Unix.S_DIR then begin
      Array.iter (fun name -> go (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end else
      Unix.unlink path
  in
  go path
;;

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"
;;

let dispatch_request ~method_ ~path ~state ?(headers = []) ~body () =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let router = Route.add_routes (Masc.Http_server_eio.Router.create ()) in
    Server_auth.publish_server_state state;
    Fun.protect ~finally:Server_auth.clear_server_state (fun () ->
      let response_buf = Buffer.create 1024 in
      let conn =
        Httpun.Server_connection.create (fun reqd ->
          Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
      in
      let has_origin =
        List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin") headers
      in
      let origin_header = if has_origin then "" else "Origin: http://127.0.0.1:8935\r\n" in
      let extra_headers =
        String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)
      in
      let request_str =
        Printf.sprintf
          "%s %s HTTP/1.1\r\n\
           Host: 127.0.0.1:8935\r\n\
           %s%sContent-Type: application/json\r\n\
           Content-Length: %d\r\n\
           \r\n\
           %s"
          method_ path
          origin_header
          extra_headers
          (String.length body)
          body
      in
      let bytes =
        Bigstringaf.of_string ~off:0 ~len:(String.length request_str) request_str
      in
      ignore
        (Httpun.Server_connection.read_eof
           conn
           bytes
           ~off:0
           ~len:(Bigstringaf.length bytes));
      let rec flush () =
        match Httpun.Server_connection.next_write_operation conn with
        | `Write iovecs ->
          let written =
            List.fold_left
              (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
                 Buffer.add_string
                   response_buf
                   (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
                 total + iov.len)
              0
              iovecs
          in
          Httpun.Server_connection.report_write_result conn (`Ok written);
          flush ()
        | `Yield | `Close _ -> ()
      in
      flush ();
      Buffer.contents response_buf))
;;

let dispatch_press ~state ?(headers = []) ~body () =
  dispatch_request ~method_:"POST" ~path:"/api/v1/msx/press" ~state ~headers ~body ()

let status_of_response response =
  match String.split_on_char ' ' response with
  | _ :: status :: _ -> int_of_string status
  | _ -> failf "could not parse response status: %S" response
;;

let test_activity_read_and_route_refusals () =
  let unavailable = Runtime.For_testing.snapshot () in
  check bool "fixture begins without published host activity" true
    (Runtime.machine_configuration () = None);
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env:_ ~sw:_ ->
      let enabled = Runtime.For_testing.snapshot () in
      let runtime_path = Filename.concat config.Masc.Workspace.base_path "runtime.toml" in
      let original = In_channel.with_open_bin runtime_path In_channel.input_all in
      Out_channel.with_open_bin runtime_path (fun channel ->
        output_string channel (original ^ "\n[machines.msx]\nenabled = false\n"));
      (match Runtime.init_default ~config_path:runtime_path with
       | Ok () -> () | Error detail -> fail detail);
      let disabled = Runtime.For_testing.snapshot () in
      let before = current_frame_number () in
      List.iter (fun (snapshot, wire, code) ->
        Runtime.For_testing.restore snapshot;
        check (option string) "read reports host activity independently of the loaded frame" (Some wire)
          (match member "activity" (Route.activity_json ~config) with Some (`String value) -> Some value | _ -> None);
        let status,body = Route.press_response ~config ~who:"unit-presser"
          ~body:{|{"keys":["space"]}|} in
        check bool "known activity refusal is HTTP 409" true (status=`Conflict);
        check bool "closed refusal code" true
          (member "ok" body = Some (`Bool false) && member "code" body = Some (`String code));
        check int "refusal never advances" before (current_frame_number ());
        check (list string) "refusal sends no input" [] (ledger_whos ()))
        [disabled,"off","activity_disabled"; unavailable,"unobserved","activity_unobserved"];
      Runtime.For_testing.restore enabled;
      let status,_ = Route.press_response ~config ~who:"unit-presser"
        ~body:{|{"keys":["space"]}|} in
      check bool "reactivation admits a new press on the same worker" true (status=`OK);
      check int "the new press advances by the default step"
        (before + Route.press_default_step_frames) (current_frame_number ())))

let test_activity_route_read_authority () =
  with_tick_machine (fun () ->
    Fun.protect ~finally:(fun () ->
      Masc.Server_startup_state.reset ();
      Server_auth.clear_server_state ()) (fun () ->
      with_attached_worker (fun ~config ~env:_ ~sw:_ ->
        let base_path = config.Masc.Workspace.base_path in
        let runtime_path = Filename.concat base_path "runtime.toml" in
        let original = In_channel.with_open_bin runtime_path In_channel.input_all in
        Out_channel.with_open_bin runtime_path (fun channel ->
          output_string channel (original ^ "\n[machines.msx]\nenabled = false\n"));
        (match Runtime.init_default ~config_path:runtime_path with
         | Ok () -> () | Error detail -> fail detail);
        Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
          let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
          let state = Masc.Mcp_server.For_testing.create_state ~base_path in
          Masc.Server_startup_state.mark_state_ready () |> Result.get_ok;
          let before = current_frame_number () in
          let get headers =
            dispatch_request ~method_:"GET" ~path:"/api/v1/msx/activity" ~state ~headers ~body:"" ()
          in
          check int "multi-account read requires credentials" 401 (status_of_response (get []));
          check int "player cannot read workspace activity" 403 (status_of_response (get player));
          let response = get worker in
          check int "reader can observe off activity" 200 (status_of_response response);
          let body = match Astring.String.cut ~sep:"\r\n\r\n" response with
            | Some (_, body) -> Yojson.Safe.from_string body
            | None -> fail "HTTP response omitted body" in
          check bool "authorized read returns host Off configuration" true
            (member "activity" body = Some (`String "off"));
          check int "activity GET does not advance machine" before (current_frame_number ());
          check int "activity endpoint has no write handler" 405
            (status_of_response
               (dispatch_request ~method_:"POST" ~path:"/api/v1/msx/activity" ~state ~headers:worker ~body:"{}" ()))))))

let test_press_route_names_the_resolved_actor () =
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env:_ ~sw:_ ->
      let base_path = config.Masc.Workspace.base_path in
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let worker_actor = Masc_test_rbac_fixture.worker_actor fx in
        let state = Masc.Mcp_server.For_testing.create_state ~base_path in
        let before = current_frame_number () in
        let refused =
          dispatch_press
            ~state
            ~headers:[]
            ~body:{|{"keys":["space"]}|}
            ()
        in
        check int "no credential is refused" 401 (status_of_response refused);
        check bool "a refused press reaches no ledger" true (ledger_whos () = []);
        check
          int
          "a refused press advances nothing"
          before
          (current_frame_number ());
        let accepted =
          dispatch_press
            ~state
            ~headers:worker
            ~body:{|{"keys":["space"]}|}
            ()
        in
        check
          int
          "a bearer press without x-masc-agent succeeds"
          200
          (status_of_response accepted);
        check
          bool
          "the ledger names the resolved principal, not a literal"
          true
          (List.mem worker_actor (ledger_whos ()));
        check
          bool
          "no edge is attributed to \"operator\""
          false
          (List.mem "operator" (ledger_whos ())))))
;;

let test_msx_routes_bind_workspace_before_effects () =
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env ~sw ->
      let base_b = config.Masc.Workspace.base_path in
      let base_a = Filename.temp_dir "msx-origin-a" "" in
      Fun.protect ~finally:(fun () -> remove_tree base_a) (fun () ->
        let config_a = Masc.Workspace.default_config base_a in
        Fs_compat.mkdir_p (Masc.Workspace.masc_dir config_a);
        Masc_test_rbac_fixture.with_fixture ~base_path:base_b (fun fx ->
          let admin_post =
            Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
          in
          let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
          let worker_pat = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
          let admin_actor = Masc_test_rbac_fixture.admin_actor fx in
          let state = Masc.Mcp_server.For_testing.create_state ~base_path:base_b in
          let config_b = Masc.Mcp_server.workspace_config state in
          let expected config = `Assoc
            ["base_path", `String (Unix.realpath config.Masc.Workspace.base_path);
             "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config))] in
          let mutations =
            ["press", ["keys", `List [`String "space"]];
             "load", ["cart", `String "game.rom"];
             "save", ["slot", `String "quick"];
             "restore", ["slot", `String "quick"];
             "disk", ["disk", `String "game.dsk"]] in
          let admin_only_routes =
            [ "load", ["cart", `String "game.rom"]
            ; "save", ["slot", `String "quick"]
            ; "restore", ["slot", `String "quick"]
            ; "disk", ["disk", `String "game.dsk"]
            ]
          in
          let pool = Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
          Executor_pool_ref.For_testing.with_pool pool (fun () ->
            let before_frame = current_frame_number () in
            let before_ledger = Lane.ledger () in
            let before_publication = Lane.current_publication () in
            let assert_no_effect () =
              check int "refusal never advances B machine" before_frame (current_frame_number ());
              check bool "refusal never writes key ledger" true (Lane.ledger () = before_ledger);
              check bool "refusal preserves machine publication" true (Lane.current_publication () = before_publication);
              check bool "refusal creates no B MSX storage" false
                (Sys.file_exists (Filename.concat (Masc.Workspace.masc_dir config_b) "msx")) in
            List.iter (fun (route, fields) ->
              let body = Yojson.Safe.to_string (`Assoc (("expected_workspace", expected config_b) :: fields)) in
              check int (route ^ " rejects anonymous caller") 401
                (status_of_response (dispatch_request ~method_:"POST" ~path:("/api/v1/msx/" ^ route)
                  ~state ~headers:[] ~body ()));
              check int (route ^ " rejects worker PAT") 403
                (status_of_response (dispatch_request ~method_:"POST" ~path:("/api/v1/msx/" ^ route)
                  ~state ~headers:worker_pat ~body ()));
              check int (route ^ " rejects admin PAT") 403
                (status_of_response (dispatch_request ~method_:"POST" ~path:("/api/v1/msx/" ^ route)
                  ~state ~headers:admin_pat ~body ()));
              assert_no_effect ()) admin_only_routes;
            List.iter (fun (route, fields) ->
              let post bindings = dispatch_request ~method_:"POST" ~path:("/api/v1/msx/" ^ route)
                ~state ~headers:admin_post
                ~body:(Yojson.Safe.to_string (`Assoc (bindings @ fields))) () in
              (* The client observed A, but the request is handled by B. *)
              check int (route ^ " rejects captured A workspace") 409
                (status_of_response (post ["expected_workspace", expected config_a]));
              assert_no_effect ();
              let wrong_root = `Assoc ["base_path", `String (Unix.realpath base_b);
                "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config_a))] in
              check int (route ^ " binds both workspace coordinates") 409
                (status_of_response (post ["expected_workspace", wrong_root]));
              assert_no_effect ();
              check int (route ^ " rejects malformed binding") 400
                (status_of_response (post ["expected_workspace", `Null]));
              check int (route ^ " rejects duplicate binding") 400
                (status_of_response (post ["expected_workspace", expected config_b;
                  "expected_workspace", expected config_b]));
              assert_no_effect ()) mutations;
            (* The terminal tells a changed workspace from an activity refusal by
               this body; a malformed binding is a 400 that names no code. *)
            let bound_press expected_workspace = Route.press_response ~config:config_b ~who:admin_actor
              ~body:(Yojson.Safe.to_string (`Assoc ["expected_workspace", expected_workspace])) in
            let refusal_of (status, body) =
              status, Result.get_ok (Msx_wire.decode body) in
            check bool "a failed precondition names its code beside the message" true
              (refusal_of (bound_press (expected config_a))
               = (`Conflict, {Msx_wire.code = Some Msx_wire.Workspace_precondition_failed;
                    message = Some "workspace precondition failed"}));
            check bool "a malformed binding names no code" true
              (refusal_of (bound_press `Null)
               = (`Bad_request, {Msx_wire.code = None;
                    message = Some "invalid expected_workspace precondition"}));
            assert_no_effect ();
            let accepted = dispatch_press ~state ~headers:admin_post
              ~body:(Yojson.Safe.to_string (`Assoc
                ["expected_workspace", expected config_b; "keys", `List [`String "space"]])) () in
            check int "matching binding admits actor press" 200 (status_of_response accepted);
            check bool "matching write names admitted actor" true (List.mem admin_actor (ledger_whos ())))))))
;;

let () =
  run
    "msx routes"
    [ ( "checkpoint"
      , [ test_case "correlated checkpoint route" `Quick test_correlated_checkpoint_route
        ; test_case "checkpoint settlement notifies possible restore" `Quick test_checkpoint_settlement_notifies_possible_restore
        ; test_case "checkpoint terminal store failure recovers without replay" `Quick test_checkpoint_terminal_store_failure_can_be_recovered
        ; test_case "checkpoint receipt durable lifecycle" `Quick test_checkpoint_receipt_lifecycle
        ; test_case "pre-effect refusal settles refused" `Quick test_pre_effect_checkpoint_refusal_settles_refused
        ; test_case "unexpected worker exception settles unknown" `Quick
            test_unexpected_worker_exception_settles_checkpoint_unknown
        ] )
    ; ( "worker_failures"
      , [ test_case "503 codes separate unavailable from outcome unknown" `Quick
            test_503_codes_separate_unavailable_from_outcome_unknown
        ; test_case "missing workers refuse without a local fallback" `Quick
            test_missing_worker_refuses_without_local_fallback ] )
    ; ( "press_json"
      , [ test_case "press result carries ok and the new frame" `Quick (fun () ->
            with_tick_machine (fun () ->
            (match
               Lane.press
                 ~who:"operator"
                 ~keys:[ Result.get_ok (Lane.key_of_string "space") ]
                 ~hold_frames:2
                 ~step_frames:6
                 ~sequence:false
             with
             | Ok obs ->
               let j = Route.press_result_json ~ok:true
                 (Some (`Assoc (Msx_machine_tools.observation_fields obs))) in
               check
                 (option bool)
                 "ok true"
                 (Some true)
                 (match member "ok" j with
                  | Some (`Bool b) -> Some b
                  | _ -> None);
               check
                 bool
                 "frame advanced past boot"
                 true
                 (match member "frame" j with
                  | Some (`Int n) -> n > Lane.boot_frames
                  | _ -> false);
               check
                 bool
                 "operator edge recorded"
                 true
                 (List.exists
                    (fun (e : Lane.entry) -> e.who = "operator")
                    (Lane.ledger ()))
             | Error e -> fail (Lane.error_to_string e));
            let j = Route.press_result_json ~ok:false ~message:"nope" None in
            check
              (option bool)
              "failure is ok:false"
              (Some false)
              (match member "ok" j with
               | Some (`Bool b) -> Some b
               | _ -> None);
            check
              (option string)
              "failure carries the message"
              (Some "nope")
              (match member "message" j with
               | Some (`String m) -> Some m
               | _ -> None)))
        ] )
    ; ( "carts_json"
      , [ test_case
            "the inventory lists the cartridges under carts/"
            `Quick
            (fun () ->
              ignore (Lane.eject () : (unit, Lane.error) result);
              with_attached_worker (fun ~config ~env:_ ~sw:_ ->
              let base = config.Masc.Workspace.base_path in
              let mk d = if not (Sys.file_exists d) then Sys.mkdir d 0o755 in
              let masc = Filename.concat base ".masc" in
              let msx = Filename.concat masc "msx" in
              let carts = Filename.concat msx "carts" in
              mk masc;
              mk msx;
              mk carts;
              let touch name =
                Out_channel.with_open_bin
                  (Filename.concat carts name)
                  (fun oc -> output_string oc "\xff")
              in
              touch "dig-dug.rom";
              touch "pac-man.rom";
              let status, j = Route.carts_response ~config in
              check bool "attached worker provides inventory" true (status = `OK);
              let names =
                match member "carts" j with
                | Some (`List items) ->
                  List.filter_map
                    (function
                      | `String s -> Some s
                      | _ -> None)
                    items
                | _ -> []
              in
              check
                bool
                "both cartridges are listed"
                true
                (List.mem "dig-dug.rom" names && List.mem "pac-man.rom" names);
              check
                (option bool)
                "nothing is loaded yet"
                (Some false)
                (match member "loaded" j with
                 | Some (`Bool b) -> Some b
                 | _ -> None)))
        ] )
    ; ( "load_result_json"
      , [ test_case
            "ok and refusal carry the shape the TUI reads"
            `Quick
            (fun () ->
              let ok =
                Route.load_result_json ~ok:true ~message:"loaded xspelunker"
              in
              check
                (option bool)
                "ok is true"
                (Some true)
                (match member "ok" ok with
                 | Some (`Bool b) -> Some b
                 | _ -> None);
              let bad =
                Route.load_result_json ~ok:false ~message:"unknown cartridge"
              in
              check
                (option bool)
                "a refusal is ok:false"
                (Some false)
                (match member "ok" bad with
                 | Some (`Bool b) -> Some b
                 | _ -> None);
              check
                (option string)
                "and carries the message"
                (Some "unknown cartridge")
                (match member "message" bad with
                 | Some (`String m) -> Some m
                 | _ -> None))
        ] )
    ; ( "press_response"
      , [ test_case
            "a field of the wrong type is a 400 naming the field"
            `Quick
            test_press_rejects_wrong_types
        ; test_case
            "changes are refused unless they name this workspace"
            `Quick
            test_changes_are_bound_to_the_expected_workspace
        ; test_case
            "the picture read after a change is refused for another workspace"
            `Quick
            test_live_read_is_bound_to_the_expected_workspace
        ; test_case
            "absent fields default and the who is the caller's"
            `Quick
            test_press_defaults_and_identity
        ] )
    ; ( "press_route"
      , [ test_case "every MSX route refuses foreign workspace with zero effects" `Quick
            test_msx_routes_bind_workspace_before_effects
        ; test_case
            "the ledger names the actor the resolver returned"
            `Quick
            test_press_route_names_the_resolved_actor
        ] )
    ; ( "activity"
      , [ test_case "activity reads and typed refusals preserve the machine" `Quick test_activity_read_and_route_refusals
        ; test_case "activity route follows read authority without execution" `Quick test_activity_route_read_authority
        ] )
    ]
;;
