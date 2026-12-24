(* POST /api/v1/msx/press against a real loaded machine, and the workspace
   check of the picture a press is followed by. *)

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
      let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:(fun () ->
        Runtime_config_commit.For_testing.restore previous_runtime;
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

let current_frame_number () =
  match Lane.frame () with
  | Some f -> f.number
  | None -> fail "missing current frame"
;;

(* With no attached worker a press runs nothing: the local machine is left as
   it was. *)
let test_missing_worker_refuses_without_local_fallback () =
  with_tick_machine (fun () ->
    let before = current_frame_number () in
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      let status, _ =
        Route.press_response ~config:(Lazy.force unwatched_config) ~who:"unit-presser"
          ~body:{|{"keys":["space"]}|}
      in
      check
        bool
        "missing attached worker cannot fall back to host mutation"
        true
        (status = `Service_unavailable);
      check
        int
        "missing attached worker preserves the local machine"
        before
        (current_frame_number ())))
;;

(* Both are a 503, but only a lost answer may have pressed the keys. *)
let test_a_lost_answer_says_to_look_before_retrying () =
  let answer error = Route.unanswered error in
  check bool "a worker that was not reached" true
    (answer (Masc.Lane_addon_exports.Unavailable "no worker") = (`Service_unavailable, "no worker"));
  check bool "a worker whose answer was lost" true
    (answer (Masc.Lane_addon_exports.Outcome_unknown "transport closed")
     = (`Service_unavailable, "transport closed; inspect the current machine before retrying"))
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

let test_press_refuses_while_the_machine_is_off () =
  let unavailable = Runtime_config_commit.For_testing.snapshot () in
  check bool "fixture begins without published host activity" true
    (Runtime.machine_configuration () = None);
  with_tick_machine (fun () ->
    with_attached_worker (fun ~config ~env:_ ~sw:_ ->
      let enabled = Runtime_config_commit.For_testing.snapshot () in
      let runtime_path = Filename.concat config.Masc.Workspace.base_path "runtime.toml" in
      let original = In_channel.with_open_bin runtime_path In_channel.input_all in
      Out_channel.with_open_bin runtime_path (fun channel ->
        output_string channel (original ^ "\n[machines.msx]\nenabled = false\n"));
      (match Runtime.init_default ~config_path:runtime_path with
       | Ok () -> () | Error detail -> fail detail);
      let disabled = Runtime_config_commit.For_testing.snapshot () in
      let before = current_frame_number () in
      List.iter (fun snapshot ->
        Runtime_config_commit.For_testing.restore snapshot;
        let status,body = Route.press_response ~config ~who:"unit-presser"
          ~body:{|{"keys":["space"]}|} in
        check bool "known activity refusal is HTTP 409" true (status=`Conflict);
        check bool "the refusal says ok:false" true (member "ok" body = Some (`Bool false));
        check int "refusal never advances" before (current_frame_number ());
        check (list string) "refusal sends no input" [] (ledger_whos ()))
        [disabled; unavailable];
      Runtime_config_commit.For_testing.restore enabled;
      let status,_ = Route.press_response ~config ~who:"unit-presser"
        ~body:{|{"keys":["space"]}|} in
      check bool "reactivation admits a new press on the same worker" true (status=`OK);
      check int "the new press advances by the default step"
        (before + Route.press_default_step_frames) (current_frame_number ())))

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

let () =
  run
    "msx routes"
    [ ( "press_response"
      , [ test_case
            "a field of the wrong type is a 400 naming the field"
            `Quick
            test_press_rejects_wrong_types
        ; test_case
            "the picture read after a change is refused for another workspace"
            `Quick
            test_live_read_is_bound_to_the_expected_workspace
        ; test_case
            "absent fields default and the who is the caller's"
            `Quick
            test_press_defaults_and_identity
        ; test_case "a missing worker refuses without a local fallback" `Quick
            test_missing_worker_refuses_without_local_fallback
        ; test_case "a lost answer says to look before retrying" `Quick
            test_a_lost_answer_says_to_look_before_retrying
        ; test_case "a machine that is off refuses" `Quick
            test_press_refuses_while_the_machine_is_off
        ] )
    ; ( "press_route"
      , [ test_case
            "the ledger names the actor the resolver returned"
            `Quick
            test_press_route_names_the_resolved_actor
        ] )
    ]
;;
