open Masc
module Api = Server_dashboard_http_keeper_api
open Yojson.Safe.Util

let () = Server_startup_state.mark_state_ready ()

(* The chat-history route separates an unknown name (404) from an unreadable
   one (503). "editor" owns tool-call rows here, so give it retained metadata
   like a Keeper that exists but is offline. *)
let write_offline_meta config name =
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("test-" ^ name) ])
      |> Result.get_ok in
  let path = Filename.concat (Workspace.keepers_runtime_dir config)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name:name Keeper_runtime_root_entry.Metadata) in
  Fs_compat.mkdir_p (Filename.dirname path);
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () ->
    output_string oc (Keeper_meta_json.meta_to_json meta |> Yojson.Safe.to_string))

let with_workspace f =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio.Switch.run (fun sw ->
      let base = Filename.temp_file "keeper-tool-lookup" "" in
      Sys.remove base;
      Unix.mkdir base 0o700;
      let state = Mcp_server.For_testing.create_state ~base_path:base in
      let config = Mcp_server.workspace_config state in
      write_offline_meta config "editor";
      let location =
        Dated_jsonl.Store.(at (Workspace.dated_store_root config) Root.Tool_calls)
      in
      let ledger = Dated_jsonl.Store.dir location in
      let store = Dated_jsonl.open_store location in
      Eio.Switch.on_release sw (fun () ->
        Dated_jsonl.close store;
        Keeper_tool_call_index.forget_for_ledger ~ledger_dir:ledger;
        Fs_compat.remove_tree base);
      f env sw state config store))

(* Content fixtures exercise the GET subroute; authorization cases pass the
   actual dashboard router to cross its Auth_gate permission middleware. *)
let get ?router ?(headers = []) ?(see_header = fun _ -> ()) state target =
  let authority =
    match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> Alcotest.fail "invalid fixture authority"
  in
  Server_request_authority.with_current authority (fun () ->
    let output = Buffer.create 1024 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      let req = Httpun.Reqd.request reqd in
      let reqd = Http_reqd.of_httpun reqd in
      match router with
      | Some router -> Http_server_eio.Router.dispatch router req reqd
      | None -> Api.handle_keeper_get_subroutes state req req reqd)
    in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
    in
    let wire = "GET " ^ target ^ " HTTP/1.1\r\nHost: localhost:8935\r\n" ^ extra_headers ^ "\r\n" in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0
              ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string output
            (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
          total + iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok bytes);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    let wire = Buffer.contents output in
    let lines = String.split_on_char '\n' wire in
    let status = match lines with
      | first :: _ ->
        (match String.split_on_char ' ' first with
         | _ :: code :: _ -> int_of_string code
         | _ -> Alcotest.fail "invalid HTTP status line")
      | [] -> Alcotest.fail "missing HTTP response"
    in
    let rec body = function
      | "\r" :: rest -> String.concat "\n" rest
      | line :: rest -> see_header line; body rest
      | [] -> Alcotest.fail "missing HTTP header boundary"
    in
    status, Yojson.Safe.from_string (body lines))

let row ~keeper ~execution_id ~ts ~output =
  let evidence =
    Keeper_file_change_evidence.edit_occurrence
      ~old_start_line:2 ~new_start_line:2 ~old_string:"before\n" ~new_string:"after\n"
    |> fun occurrence -> Keeper_file_change_evidence.edited [ occurrence ]
    |> Keeper_file_change_evidence.to_yojson
  in
  `Assoc
    [ "record_kind", `String "tool_call"; "wire_outcome", `String "ok"
    ; "duration_ms", `Float 3.
    ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
    ; "keeper", `String keeper; "execution_id", `String execution_id
    ; "ts", `Float ts; "tool", `String "Edit"; "output", `String output
    ; "input", `Assoc [ "path", `String "story.md" ]
    ; "file_change_evidence", evidence
    ; "artifact_refs", `List [ `Assoc [ "_blob", `Assoc [ "sha256", `String (String.make 64 'a');
        "bytes", `Int 123; "mime", `String "application/octet-stream"; "preview", `String "" ] ] ]
    ]

let append store row = Dated_jsonl.append store row

let calls_at_closing config store keeper =
  let trace_id = "trace-a" in
  ignore (Masc_test_deps.write_closed_turn_log ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_name:keeper ~trace_id [ 1 ]);
  let call trace turn id =
    let fields = row ~keeper ~execution_id:id ~ts:1.5 ~output:id |> to_assoc in
    append store (`Assoc (("trace_id", `String trace) :: ("keeper_turn_id", `Int turn) :: fields))
  in
  call trace_id 1 "wanted";
  call trace_id 2 "next";
  call "trace-b" 1 "recreated"

(* A notice exposes the timing of work even though the browser has to
   request the phase separately. Compare the actual HTTP response with
   live and buffered deliveries, including a reader revoked in between. *)
let check_curator_delivery (fx : Masc_test_rbac_fixture.t) ~read =
  let module Rbac = Masc_test_rbac_fixture in
  let module Readers = Server_keeper_event_readers in
  let request_authority =
    Server_request_authority.of_host_port ~host:"localhost" ~port:8935 |> Result.get_ok in
  let reader access headers =
    let req = Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) `GET "/mcp" in
    let request = Server_auth_gate_wrappers.gate_request ~request_authority req in
    let admission = Readers.admission access request in
    Alcotest.(check bool) "credential may use its own stream" true (Readers.still_admitted admission);
    Readers.may_read admission
  in
  let member = Rbac.pat_headers fx.worker_pat and player = Rbac.player_session_headers fx in
  let permitted = reader Route_access.Read_auth member in
  let denied = reader (Route_access.Permission Masc_domain.CanPlayMachine) player in
  let announce scope = Workspace_dataset_event.announce_dashboard_observation ~scope `Memory_curator in
  let floor = Sse.current_id () in
  let curator payload =
    Sse_event.dashboard_observation_changed_payload_of_json payload =
      Ok { topic = `Memory_curator; scope = `Workspace } in
  let count (replay : Sse.replay) =
    replay.deliveries
    |> List.filter (fun (d : Sse.delivery) ->
      match Sse_event.dashboard_observation_changed_payload_of_json d.payload with
      | Ok payload -> payload.topic = `Memory_curator
      | Error _ -> false)
    |> List.length in
  let replayed may_read =
    Sse.replay_after_for_session ~may_read ~session_id:"curator-observer"
      ~kind:Sse.Observer floor |> count in
  let listen may_read f =
    let id = "curator:" ^ Random_id.uuid_v7 () and received = ref 0 in
    Sse.subscribe_external ~id ~may_read
      ~callback:(fun event -> if curator event.ext_payload then incr received) ();
    Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () -> f received)
  in
  listen permitted @@ fun live ->
  listen denied @@ fun hidden ->
  announce `Workspace;
  Alcotest.(check int) "a read token can get the status" 200 (fst (read member));
  Alcotest.(check int) "a Player cannot get the status" 403 (fst (read player));
  Alcotest.(check int) "a read token sees the change live" 1 !live;
  Alcotest.(check int) "a read token sees it during replay" 1 (replayed permitted);
  Alcotest.(check int) "a Player does not see it live" 0 !hidden;
  Alcotest.(check int) "a Player does not see it during replay" 0 (replayed denied);
  announce (`Keeper "editor");
  Alcotest.(check int) "the Curator cannot announce a Keeper scope" 1 (replayed (fun _ -> true));
  Authz_pat.revoke fx.zone ~user_id:fx.worker_user_id (Authz_credential_token.Pat.id fx.worker_pat)
  |> Result.get_ok;
  announce `Workspace;
  Alcotest.(check bool) "the token no longer reads the status" false (fst (read member) = 200);
  Alcotest.(check int) "the existing subscriber receives nothing more" 1 !live;
  Alcotest.(check int) "revoking a token hides even the earlier notice" 0 (replayed permitted);
  Alcotest.(check int) "both notices remain for a current reader" 2
    (replayed (reader Route_access.Read_auth (Rbac.worker_headers fx)))

let test_curator_status_follows_the_current_reader () =
  let module Rbac = Masc_test_rbac_fixture in
  let module Curator = Server_workspace_memory_curator in
  with_workspace (fun env sw state config _store ->
    let base_path = config.base_path in
    Masc_test_deps.with_workspace base_path @@ fun () ->
    Rbac.with_fixture ~base_path ~operator_keepers:["editor"] @@ fun fx ->
    let saved = Server_auth.For_testing.snapshot_server_state () in
    Eio.Switch.on_release sw (fun () -> Server_auth.For_testing.restore_server_state saved);
    Server_auth.publish_server_state state;
    let router = Server_routes_http_routes_dashboard.add_routes
        ~sw ~clock:(Eio.Stdenv.clock env) (Http_server_eio.Router.create ()) in
    let read ?see_header headers =
      get ~router ~headers ?see_header state "/api/v1/dashboard/workspace-memory-curator" in
    let worker = Rbac.worker_headers fx and admin = Rbac.admin_headers fx in
    let operator_token user_id =
      let open Authz_types in
      let scope =
        { Authorization_scope.all with
          allowed_effects = Effect_scope.only Effect.(Set.of_list [Read_state; Manage_operator_keeper]) }
      in
      match Authz_pat.issue fx.zone ~user_id ~draw:(fun () -> Random_id.hex ~bytes:16)
              ~scope ~expires_at_ms:None with
      | Ok token -> Rbac.pat_headers token
      | Error err -> Alcotest.fail (Authz_write.error_to_string err)
    in
    let privileged = operator_token fx.admin_user_id in
    let scoped_worker = operator_token fx.worker_user_id in
    let owner headers =
      let directives = ref [] in
      let see_header line =
        match String.split_on_char ':' (String.lowercase_ascii line) with
        | ["cache-control"; value] ->
          directives := List.map String.trim (String.split_on_char ',' value) @ !directives
        | _ -> ()
      in
      let status, body = read ~see_header headers in
      Alcotest.(check int) "state reader may check progress" 200 status;
      Alcotest.(check bool) "responses cannot be reused by another session" true
        (List.mem "private" !directives && List.mem "no-store" !directives);
      member "owner" body
    in
    Alcotest.(check int) "anonymous read denied" 401 (fst (read []));
    Alcotest.(check bool) "no owner still means no owner" true (owner worker = `Null);
    (* Produce an actual read failure. The owner must finish its pass before
       we compare what different sessions can see of that same failure. *)
    let directory = Workspace_memory_ledger.directory ~base_path in
    Fs_compat.mkdir_p directory;
    Fs_compat.save_file_atomic_strict (Filename.concat directory "ledger.json") "{"
    |> Result.get_ok;
    Curator.start ~sw ~config;
    Fun.protect ~finally:(fun () -> Curator.For_testing.stop ~base_path) @@ fun () ->
    (match Curator.For_testing.await_idle ~base_path () with
     | Owner_idle _ -> ()
     | Owner_stopped | Owner_missing -> Alcotest.fail "no classification attempt");
    let diagnostic headers =
      let observed = owner headers in
      Alcotest.(check int) "operator sees no recorded assignments on startup failure" 0
        (observed |> member "assignment_history" |> member "confirmed" |> Yojson.Safe.Util.to_int);
      Alcotest.(check bool) "an empty history carries no unconfirmed outcome" true
        (observed |> member "assignment_history" |> member "outcomes" = `List []);
      let work = member "work_history" observed in
      Alcotest.(check bool) "an inventory failure withdrew no model request" true
        (member "withdrawals" work = `Assoc []);
      Alcotest.(check bool) "the inventory failed before any search answer" true
        (member "search_rejections" work = `Assoc []);
      Alcotest.(check int) "the owner attempted no classification" 0
        (work |> member "classify" |> member "dispatched" |> Yojson.Safe.Util.to_int);
      let outcome = observed |> member "last_pass" |> member "outcome" in
      let failure = member "classification" outcome in
      Alcotest.(check bool) "operator can diagnose the failed pass" true
        (member "kind" failure = `String "host_failed");
      member "detail" failure |> to_string
    in
    let detail = diagnostic admin in
    Alcotest.(check bool) "a real diagnostic was present" true (String.length detail > 0);
    List.iter (fun headers ->
      let visible = owner headers in
      Alcotest.(check bool) "only the phase crosses the member boundary" true
        (visible = `Assoc ["phase", `String "idle"]))
      [worker; Rbac.pat_headers fx.worker_pat; Rbac.pat_headers fx.admin_pat; scoped_worker];
    Alcotest.(check string) "admin token naming the operator effect sees the same failure"
      detail (diagnostic privileged);
    Alcotest.(check string) "switching readers did not consume the diagnostic" detail (diagnostic admin);
    check_curator_delivery fx ~read:(fun headers -> read headers))

let test_raw_io_routes_require_admin () =
  with_workspace (fun env sw state config store ->
    Masc_test_rbac_fixture.with_fixture ~base_path:config.base_path ~operator_keepers:[ "editor" ]
      (fun fx ->
        Masc_test_rbac_fixture.create_person_keeper
          fx
          ~owner:fx.worker_user_id
          ~keeper_id:"worker-editor"
          ~engine_name:"worker-editor";
        write_offline_meta config "worker-editor";
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let admin = Masc_test_rbac_fixture.admin_headers fx in
        let saved = Server_auth.For_testing.snapshot_server_state () in
        Eio.Switch.on_release sw (fun () -> Server_auth.For_testing.restore_server_state saved);
        Server_auth.publish_server_state state;
        let router = Server_routes_http_routes_dashboard.add_routes
          ~sw ~clock:(Eio.Stdenv.clock env) (Http_server_eio.Router.create ()) in
        let personal = Server_routes_http_routes_lane_webhooks.add_routes (Http_server_eio.Router.create ()) in
        let mine keeper =
          get ~router:personal ~headers:(Masc_test_rbac_fixture.worker_headers fx) state
            ("/api/v1/external-activity/mine/calls?keeper=" ^ keeper ^ "&turn_ref=trace-a%231&limit=1")
        in
        calls_at_closing config store "worker-editor";
        let connector selection keeper =
          get ~router:personal ~headers:(Masc_test_rbac_fixture.worker_headers fx) state
            ("/api/v1/external-activity/mine/calls?keeper=" ^ keeper ^ "&from=1&until=2&selection=" ^ selection)
        in
        let failures = connector "connector_failures" in
        Alcotest.(check int) "calls respect ownership" 403 (fst (connector "connector_calls" "editor"));
        let status, own = connector "connector_calls" "worker-editor" in
        Alcotest.(check int) "owner reads calls" 200 status;
        Alcotest.(check string) "the calls were selected" "connector_calls"
          (member "window" own |> member "scope" |> to_string);
        Alcotest.(check int) "failures respect ownership" 403 (fst (failures "editor"));
        let status, own = failures "worker-editor" in
        Alcotest.(check int) "owner reads failures" 200 status;
        let window = member "window" own in
        Alcotest.(check string) "selection confirmed" "connector_failures" (member "scope" window |> to_string);
        Alcotest.(check bool) "global retention is private" false (List.mem "ledger_from" (keys window));
        Alcotest.(check int) "scope is checked before looking for a turn" 403 (fst (mine "editor"));
        let status, summary = mine "worker-editor" in
        Alcotest.(check int) "owner gets a turn summary" 200 status;
        Alcotest.(check bool) "normal clock in personal summary" false
          (summary |> member "window" |> member "clock_reversed" |> to_bool);
        Alcotest.(check bool) "neighbouring calls do not truncate a summary" false
          (summary |> member "window" |> member "truncated" |> to_bool);
        Alcotest.(check (list (list string))) "only summary fields"
          [ [ "duration_ms"; "outcome"; "task_id"; "tool"; "ts" ] ]
          (member "entries" summary |> to_list |> List.map (fun entry -> List.sort String.compare (keys entry)));
        append store
          (`Assoc
              (("failure_class", `String "from-another-version")
               :: to_assoc (row ~keeper:"worker-editor" ~execution_id:"unread" ~ts:1.6 ~output:"")));
        let status, own =
          get ~router:personal ~headers:(Masc_test_rbac_fixture.worker_headers fx) state
            "/api/v1/external-activity/mine/calls?keeper=worker-editor"
        in
        Alcotest.(check int) "one unreadable row does not refuse the owner" 200 status;
        Alcotest.(check string) "the answer says it has a hole" "coverage_gap"
          (member "health" own |> to_string);
        Alcotest.(check int) "the hole is counted among the rows read" 1
          ((member "scanned" own |> to_int) - List.length (member "entries" own |> to_list));
        let fork headers keeper query =
          get ~router ~headers state ("/api/v1/keepers/" ^ keeper ^ "/forks?" ^ query) in
        let parent = "view=parent&turn_ref=trace-a%231" in
        let status, body = fork admin "editor" parent in
        Alcotest.(check int) "admin may inspect a parent" 200 status;
        Alcotest.(check bool) "report is bound to the requested turn"
          true (member "turn_ref" body = `String "trace-a#1" && member "rows" body = `List []);
        Alcotest.(check int) "worker cannot inspect parent" 403 (fst (fork worker "editor" parent));
        Alcotest.(check int) "no anonymous fork reads" 401 (fst (fork [] "editor" parent));
        let private_status, private_denial = fork admin "worker-editor" parent in
        let unknown_status, unknown_denial = fork admin "unregistered" parent in
        Alcotest.(check int) "an admin cannot read a personal parent" 403 private_status;
        Alcotest.(check int) "an absent parent has the same access boundary" 403 unknown_status;
        Alcotest.(check bool) "the response cannot distinguish personal and missing Keepers"
          true (Yojson.Safe.equal private_denial unknown_denial);
        List.iter (fun q ->
          Alcotest.(check int) "bad origin cannot fall through to Keeper history" 400
            (fst (fork admin "editor" q)))
          ["view=parent"; "view=recent&turn_ref=trace-a%231"; "turn_ref=trace-a%231";
           parent ^ "&turn_ref=trace-b%232"; "view=parent&turn_ref=missing"; parent ^ "&before=0"];
        let secret = "operator-only retained Read or Shell output" in
        append store (row ~keeper:"editor" ~execution_id:"protected"
          ~ts:(Unix.gettimeofday ()) ~output:secret);
        let trace_id="trace-protected-original" in
        let turn_ref=Ids.Turn_ref.make ~trace_id ~absolute_turn:1 in
        append store (`Assoc ["ts",`Float (Unix.gettimeofday ());
          "record_kind",`String "tool_call";"keeper",`String "editor";
          "agent_name",`String "editor";"execution_id",`String "protected-original";
          "trace_id",`String trace_id;"session_id",`String trace_id;
          "keeper_turn_id",`Int 1;"turn",`Int 0;"planned_index",`Int 0;
          "turn_kind",`String "direct";"tool",`String "Execute";
          "tool_use_id",`String "provider-original";
          "tool_observation",Tool_observation.to_yojson
            {attribution=Agent_observation.Pathless;turn_ref;declared_progress=None}]);
        let original_target expected_base expected_root = Uri.make
          ~path:"/api/v1/keepers/editor/tool-result"
          ~query:["execution_id",["protected-original"];
            "expected_base_path",[expected_base];
            "expected_masc_root",[expected_root]] ()
          |> Uri.to_string in
        (* Match the canonical pair advertised by the server. macOS temporary
           directories can be reached through /var while realpath uses /private/var. *)
        let expected_base=Unix.realpath config.base_path in
        let expected_root=Unix.realpath (Workspace.masc_dir config) in
        let original_path=original_target expected_base expected_root in
        let anonymous,_=get ~router state original_path in
        let worker_status,_=get ~router ~headers:worker state original_path in
        let admin_status,body=get ~router ~headers:admin state original_path in
        Alcotest.(check int) "original source denies anonymous reads" 401 anonymous;
        Alcotest.(check int) "original source denies Worker reads" 403 worker_status;
        Alcotest.(check int) "workspace-bound Admin original read is accepted" 200 admin_status;
        Alcotest.(check string) "unpublished original turn must remain pending" "pending"
          (body |> member "state" |> to_string);
        List.iter (fun path ->
          let wrong_status,wrong_body=get ~router ~headers:admin state path in
          Alcotest.(check int) "original read cannot cross workspace precondition" 409 wrong_status;
          Alcotest.(check string) "workspace conflict comes from common middleware"
            "workspace_precondition_failed" (wrong_body |> member "code" |> to_string))
          [ original_target (Filename.concat expected_base "different-workspace") expected_root
          ; original_target expected_base (Filename.concat expected_root "different-root") ];
        let worker_on_operator_status, _ = get ~router ~headers:worker state
          "/api/v1/keepers/editor/chat/history" in
        Alcotest.(check int) "Worker denied private chat history of Operator Keeper (D4)" 403
          worker_on_operator_status;
        let admin_safe_status, admin_safe_body = get ~router ~headers:admin state
          "/api/v1/keepers/editor/chat/history" in
        Alcotest.(check int) "Admin retains safe chat history of Operator Keeper" 200
          admin_safe_status;
        Alcotest.(check bool) "safe history does not return raw ledger output" false
          (String_util.contains_substring (Yojson.Safe.to_string admin_safe_body) secret);
        let owner_safe_status, owner_safe_body = get ~router ~headers:worker state
          "/api/v1/keepers/worker-editor/chat/history" in
        Alcotest.(check int) "Worker retains safe chat history of own Person Keeper (D4)" 200
          owner_safe_status;
        Alcotest.(check bool) "own Person Keeper history does not leak raw ledger output" false
          (String_util.contains_substring (Yojson.Safe.to_string owner_safe_body) secret);
        let admin_on_person_status, _ = get ~router ~headers:admin state
          "/api/v1/keepers/worker-editor/chat/history" in
        Alcotest.(check int) "Admin denied private chat history of Person Keeper (D4)" 403
          admin_on_person_status))

(* How long the history request is given to answer while the only executor
   worker is busy. Encoded on the serving fiber it answers within a few
   milliseconds; encoded on the executor it cannot answer at all until the
   worker frees. *)
let busy_worker_polls = 100
let busy_worker_poll_interval_s = 0.01

(* The history body is large and polled, so its serialisation, validator and
   compression run on the CPU executor: with the only worker busy the response
   waits, and once the worker frees it is served. *)
let test_chat_history_body_is_encoded_on_the_cpu_executor () =
  with_workspace (fun env sw state _config _store ->
    let pool = Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    Executor_pool_ref.For_testing.with_pool pool (fun () ->
      let occupied, occupied_u = Eio.Promise.create () in
      let release, release_u = Eio.Promise.create () in
      Eio.Fiber.fork ~sw (fun () ->
        Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
          Eio.Promise.resolve occupied_u ();
          Eio.Promise.await release));
      Eio.Promise.await occupied;
      let answered = ref None in
      let clock = Eio.Stdenv.clock env in
      Eio.Fiber.both
        (fun () -> answered := Some (get state "/api/v1/keepers/editor/chat/history"))
        (fun () ->
          let rec wait polls =
            if polls > 0 && Option.is_none !answered then (
              Eio.Time.sleep clock busy_worker_poll_interval_s;
              wait (polls - 1))
          in
          wait busy_worker_polls;
          Alcotest.(check bool) "the response waits for the busy worker" true
            (Option.is_none !answered);
          Eio.Promise.resolve release_u ());
      match !answered with
      | Some (status, _) -> Alcotest.(check int) "then it is served" 200 status
      | None -> Alcotest.fail "the history route never answered"))

let () =
  Alcotest.run "keeper_exact_tool_output_http"
    [ "GET /workspace-memory-curator",
      [ Alcotest.test_case "status is scoped to each dashboard reader" `Quick
          test_curator_status_follows_the_current_reader ]
    ; "a Keeper's private reads",
      [ Alcotest.test_case "raw I/O requires an Admin token" `Quick test_raw_io_routes_require_admin
      ; Alcotest.test_case "the chat history body is encoded on the CPU executor" `Quick
          test_chat_history_body_is_encoded_on_the_cpu_executor
      ] ]
