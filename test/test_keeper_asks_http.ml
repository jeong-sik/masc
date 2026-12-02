open Alcotest
open Masc

(* Long enough for every route here; a connection still open after it would
   stay open on a real socket too. *)
let connection_patience_s = 10.0

(* The two loops gluten-eio runs for one connection (gluten_eio.ml [IO_loop]),
   over a client that sends [raw] and then closes its side. The handler runs on
   the read side while the write side drains, so a streaming handler that waits
   for each frame is driven as on a socket, and the exchange ends only when
   httpun ends both sides. As gluten-eio does, a reader that closes while the
   writer still runs reports the end of input, which ends a streaming body
   (gluten_eio.ml [`Close] branch). *)
let localhost_request_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct localhost request authority"

let format_headers headers =
  List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
  |> String.concat ""

let wire_raw_response ~clock ?(meth=`GET) ?(body="") ?(headers=[]) ?(http_version="HTTP/1.1") ~router target =
  Server_request_authority.with_current (localhost_request_authority ()) (fun () ->
    let output = Buffer.create 4096 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let raw = Printf.sprintf "%s %s %s\r\nHost: localhost:8935\r\n%sContent-Length: %d\r\n\r\n%s"
        (Httpun.Method.to_string meth) target http_version (format_headers headers) (String.length body) body in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    let await_wakeup register =
      let ready, resolve = Eio.Promise.create () in
      register connection (fun () -> Eio.Promise.resolve resolve ());
      Eio.Promise.await ready in
    let write_closed = ref false in
    let rec read_loop off = match Httpun.Server_connection.next_read_operation connection with
      | `Read ->
        let consumed = Httpun.Server_connection.read_eof connection input ~off
            ~len:(Bigstringaf.length input - off) in
        read_loop (off + consumed)
      | `Yield -> await_wakeup Httpun.Server_connection.yield_reader; read_loop off
      | `Close ->
        if not !write_closed then Httpun.Server_connection.report_exn connection End_of_file in
    let rec write_loop () = match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
          total+iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        write_loop ()
      | `Yield -> await_wakeup Httpun.Server_connection.yield_writer; write_loop ()
      | `Close _ -> write_closed := true in
    (match Eio.Time.with_timeout clock connection_patience_s (fun () ->
       Ok (Eio.Fiber.both (fun () -> read_loop 0) write_loop)) with
     | Ok () -> ()
     | Error `Timeout -> failf "%s: the connection was still open after %.0f seconds" target
         connection_patience_s);
    let raw = Buffer.contents output in
    let boundary = Str.search_forward (Str.regexp_string "\r\n\r\n") raw 0 in
    let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
    status, String.sub raw (boundary+4) (String.length raw-boundary-4))

let wire_response ~clock ?meth ?body ?headers ~router target =
  let status,body = wire_raw_response ~clock ?meth ?body ?headers ~router target in
  status,Yojson.Safe.from_string body

(* Simulates a client closing the SSE socket on the very first write so
   [Server_sse_response.send] returns [Closed] while concurrent [on_source]
   fibers and the trailing [Followup_completed] still execute. Any exception
   escaping the router (such as [Eio.Mutex.Poisoned]) is captured explicitly. *)
let wire_close_on_first_write ~clock ?(headers=[]) ?(http_version="HTTP/1.0") ~router target =
  Server_request_authority.with_current (localhost_request_authority ()) (fun () ->
    let handler_exn = ref None in
    let saw_write = ref false in
    let connection = Httpun.Server_connection.create (fun reqd ->
      try
        Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)
      with exn ->
        handler_exn := Some (Printexc.to_string exn);
        raise exn) in
    let raw = Printf.sprintf "GET %s %s\r\nHost: localhost:8935\r\n%sContent-Length: 0\r\n\r\n"
        target http_version (format_headers headers) in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    let await_wakeup register =
      let ready, resolve = Eio.Promise.create () in
      register connection (fun () -> Eio.Promise.resolve resolve ());
      Eio.Promise.await ready in
    let write_closed = ref false in
    let rec read_loop off = match Httpun.Server_connection.next_read_operation connection with
      | `Read ->
        let consumed = Httpun.Server_connection.read_eof connection input ~off
            ~len:(Bigstringaf.length input - off) in
        read_loop (off + consumed)
      | `Yield -> await_wakeup Httpun.Server_connection.yield_reader; read_loop off
      | `Close ->
        if not !write_closed then Httpun.Server_connection.report_exn connection End_of_file in
    let rec write_loop () = match Httpun.Server_connection.next_write_operation connection with
      | `Write _ ->
        saw_write := true;
        Httpun.Server_connection.report_write_result connection `Closed;
        write_loop ()
      | `Yield -> await_wakeup Httpun.Server_connection.yield_writer; write_loop ()
      | `Close _ -> write_closed := true in
    (match Eio.Time.with_timeout clock connection_patience_s (fun () ->
       Ok (Eio.Fiber.both (fun () -> read_loop 0) write_loop)) with
     | Ok () -> ()
     | Error `Timeout -> failf "%s: early-close connection hung" target);
    !saw_write, !handler_exn)

let test_original_questions_are_bound_to_receiving_workspace () =
  let dir = Filename.temp_file "masc-asks-http-" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  let prior_startup = Server_startup_state.snapshot () in
  let prior_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect ~finally:(fun () ->
    Server_auth.For_testing.restore_server_state prior_state;
    Server_startup_state.For_testing.restore prior_startup;
    Fs_compat.clear_fs ();
    Masc_test_deps.cleanup_test_workspace dir) (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let name = "original-asker" in
    Masc_test_rbac_fixture.with_fixture ~base_path:dir
      ~operator_keepers:[ name; "alpha-asker" ] (fun fx ->
    Eio.Switch.run @@ fun sw ->
    Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw (fun () ->
    let state = Mcp_server.For_testing.create_state ~base_path:dir in
    let config = Mcp_server.workspace_config state in
    ignore (Workspace.init config ~agent_name:None);
    Server_auth.For_testing.restore_server_state (Some state);
    (match Server_startup_state.mark_state_ready () with
     | Ok () -> () | Error error -> fail (Server_startup_state.state_ready_error_to_string error));
    let meta = match Masc_test_deps.meta_of_json_fixture
        (`Assoc ["name",`String name;"trace_id",`String "original-ask-trace"]) with
      | Ok value -> value | Error detail -> fail detail in
    let entry = Keeper_registry.register_offline ~base_path:config.base_path name meta in
    Fun.protect ~finally:(fun () -> ignore (Keeper_registry.unregister_exact entry)) (fun () ->
      let valid render = function Ok value -> value | Error error -> fail (render error) in
      let choice = Keeper_ask.choice ~choice_id:"later" ~label:"After lunch" ()
        |> valid Keeper_ask.invalid_choice_to_string in
      let question = Keeper_ask.question ~question_id:"window" ~header:"Window" ~prompt:"When?"
        ~mode:Keeper_ask.Single ~free_text:Keeper_ask.Choices_only ~choices:[choice]
        |> valid Keeper_ask.invalid_question_to_string in
      let ask = Keeper_ask.ask ~ask_id:"original-ask" ~keeper_name:name ~questions:[question]
        ~source_turn_ref:(Ids.Turn_ref.make ~trace_id:"original-ask-trace" ~absolute_turn:17)
        ~continuation:(Keeper_continuation_channel.unrouted "workspace-bound read fixture") ~asked_at:42. ()
        |> valid Keeper_ask.invalid_ask_to_string in
      Keeper_ask_store.record_ask ~base_path:config.base_path ask |> valid Fun.id;
      let router =
        Server_routes_http_routes_keepers.add_routes ~sw ~clock:(Eio.Stdenv.clock env)
          (Http_server_eio.Router.create ())
      in
      let admin_get = Masc_test_rbac_fixture.admin_headers fx in
      let admin_post =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
      in
      let clock = Eio.Stdenv.clock env in
      let wire_response ?meth ?body ?(headers=admin_get) ~router target =
        wire_response ~clock ?meth ?body ~headers ~router target
      and wire_raw_response ?http_version ?(headers=admin_get) ~router target =
        wire_raw_response ~clock ?http_version ~headers ~router target
      in
      let base = Unix.realpath config.base_path and root = Unix.realpath (Workspace.masc_dir config) in
      let encode = Uri.pct_encode ~component:`Query_value in
      let query = "expected_base_path=" ^ encode base ^ "&expected_masc_root=" ^ encode root in
      let path = "/api/v1/keepers/asks" in
      let check_workspace body =
        let open Yojson.Safe.Util in
        let ws = body |> member "workspace" in
        check string "workspace base_path matches" base (ws |> member "base_path" |> to_string);
        check string "workspace masc_root matches" root (ws |> member "masc_root" |> to_string)
      in
      List.iter (fun suffix ->
        let status,body = wire_response ~router (path ^ suffix) in
        check int "bound named and fleet reads succeed" 200 status;
        check_workspace body;
        check bool "response marks state_ready" true
          Yojson.Safe.Util.(body |> member "state_ready" |> to_bool);
        let rows = Yojson.Safe.Util.(body |> member "asks" |> to_list) in
        match rows with
        | [row] ->
          let open Yojson.Safe.Util in
          check string "HTTP preserves exact original asking execution" "original-ask-trace#17"
            (row |> member "source_turn_ref" |> to_string);
          check string "original ask survives the wire" ask.ask_id
            (row |> member "ask_id" |> to_string);
          check string "original Keeper survives the wire" name
            (row |> member "keeper" |> to_string);
          (match row |> member "questions" |> to_list with
           | [question] ->
             (match question |> member "choices" |> to_list with
              | [choice] ->
                check string "answer still names original choice" "later"
                  (choice |> member "choice_id" |> to_string)
              | _ -> fail "original choice missing")
           | _ -> fail "original question missing")
        | _ -> fail "expected original Ask row")
        ["?" ^ query; "?name=" ^ name ^ "&" ^ query];
      List.iter (fun (suffix,expected_status) ->
        let status,body = wire_response ~router (path ^ "?name=unregistered&" ^ suffix) in
        check int "workspace precondition precedes Keeper lookup" expected_status status;
        check bool "refusal carries no questions" true (Yojson.Safe.Util.member "asks" body=`Null))
        ["expected_base_path=" ^ encode base,400;
         "expected_masc_root=" ^ encode root,400;
         query ^ "&expected_base_path=" ^ encode base,400;
         query ^ "&expected_masc_root=" ^ encode root,400;
         "expected_base_path=relative&expected_masc_root=" ^ encode root,400;
         "expected_base_path=" ^ encode (base ^ "-other") ^ "&expected_masc_root=" ^ encode root,409;
         "expected_base_path=" ^ encode base ^ "&expected_masc_root=" ^ encode (root ^ "-other"),409];
      let status,body = wire_response ~router path in
      check int "fleet readers can request actual workspace identity" 200 status;
      check_workspace body;
      ignore (Keeper_registry.unregister_exact entry);
      List.iter (fun suffix ->
        let status,body = wire_response ~router (path ^ suffix) in
        check int "durable questions remain visible without live registration" 200 status;
        check_workspace body;
        let open Yojson.Safe.Util in
        check int "original open question survives offline state" 1
          (body |> member "open_count" |> to_int);
        check (list string) "same original question survives" [ask.ask_id]
          (body |> member "asks" |> to_list |> List.map (fun row -> row |> member "ask_id" |> to_string)))
        ["?" ^ query; "?name=" ^ name ^ "&" ^ query];
      let answer ?(choice_id="later") ask_id =
        let body = Yojson.Safe.to_string (`Assoc ["name",`String name;"ask_id",`String ask_id;
          "answers",`List [`Assoc ["question_id",`String "window";"response",
            `Assoc ["kind",`String "chose";"choice_ids",`List [`String choice_id]]]]]) in
        wire_response ~meth:`POST ~body ~headers:admin_post ~router "/api/v1/keepers/ask-answer" in
      let status,_ = answer ~choice_id:"not-an-original-choice" ask.ask_id in
      check int "offline answers still validate the original choice" 400 status;
      let status,body = answer ask.ask_id in
      check int "offline original question is durably answered" 200 status;
      check bool "answer receipt marks recorded" true
        Yojson.Safe.Util.(body |> member "recorded" |> to_bool);
      check string "answer receipt names original ask" ask.ask_id
        Yojson.Safe.Util.(body |> member "ask_id" |> to_string);
      let followup_path = path ^ "?name=" ^ name ^ "&answer_progress_for=" ^ ask.ask_id ^ "&" ^ query in
      let status,body = wire_response ~router followup_path in
      check int "one exact original answer followup is readable offline" 200 status;
      check_workspace body;
      (let open Yojson.Safe.Util in
       let progress = body |> member "answer_progress" in
       check string "followup state is observed" "observed"
         (progress |> member "state" |> to_string);
       let reactions = progress |> member "reaction_evidence" in
       check string "reactions observed" "observed" (reactions |> member "state" |> to_string);
       check bool "queued delivery alone cannot invent turn start" true
         (reactions |> member "turn_started_at" = `Null);
       check bool "queued delivery alone cannot invent turn finish" true
         (reactions |> member "turn_finished_at" = `Null);
       check string "HTTP preserves absence of original Task binding" "unlinked"
         (progress |> member "linked_task" |> member "state" |> to_string));
      (* HTTP/1.0 uses close framing so this in-memory transport can inspect
         SSE payloads without implementing an independent chunk decoder. *)
      let status,body = wire_raw_response ~http_version:"HTTP/1.0" ~router
          (followup_path ^ "&answer_progress_stream=true") in
      check int "exact original followup streams through the real route" 200 status;
      let frames =
        Sse_wire.data_payloads_of_stream body
        |> List.map Yojson.Safe.from_string
      in
      let states =
        List.map (fun frame ->
          check_workspace frame;
          Yojson.Safe.Util.(frame |> member "answer_progress" |> member "state" |> to_string))
          frames
      in
      check bool "HTTP stream starts with started and finishes with complete" true
        (match states, List.rev states with
         | "started" :: _, "complete" :: _ -> List.length frames >= 5
         | _ -> false);
      let saw_write, early_close_exn =
        wire_close_on_first_write ~clock ~headers:admin_get ~router
          (followup_path ^ "&answer_progress_stream=true")
      in
      check bool "early-close stream attempted initial SSE write" true saw_write;
      check (option string)
        "early client close completes concurrent followup fibers without poisoning send_mu"
        None early_close_exn;
      List.iter (fun suffix ->
        let status,_ = wire_response ~router (followup_path ^ suffix) in
        check int "ambiguous stream selection is rejected" 400 status)
        ["&answer_progress_stream=true&answer_progress_stream=true";"&answer_progress_stream=unknown"];
      let status,_ = wire_response ~router (followup_path ^ "&answer_progress_for=another") in
      check int "ambiguous question identity is rejected" 400 status;
      let status,_ = wire_response ~router (path ^ "?answer_progress_for=" ^ ask.ask_id ^ "&" ^ query) in
      check int "followup cannot silently switch to a fleet scan" 400 status;
      let status,body = answer ask.ask_id in
      check int "repeated offline answer retains canonical winner" 409 status;
      check string "duplicate answer reports answered state" "answered"
        Yojson.Safe.Util.(body |> member "state" |> to_string);
      check bool "duplicate answer preserves recorded=true" true
        Yojson.Safe.Util.(body |> member "recorded" |> to_bool);
      check string "duplicate answer preserves ask_id" ask.ask_id
        Yojson.Safe.Util.(body |> member "ask_id" |> to_string);
      let status,_ = answer "unknown-original-ask" in
      check int "offline admission still requires the original recorded ask" 404 status;
      let second_ask = Keeper_ask.ask ~ask_id:"alpha-ask" ~keeper_name:"alpha-asker" ~questions:[question]
        ~source_turn_ref:(Ids.Turn_ref.make ~trace_id:"alpha-ask-trace" ~absolute_turn:3)
        ~continuation:(Keeper_continuation_channel.unrouted "workspace-bound read fixture") ~asked_at:43. ()
        |> valid Keeper_ask.invalid_ask_to_string in
      Keeper_ask_store.record_ask ~base_path:config.base_path second_ask |> valid Fun.id;
      let status,body = wire_response ~router (path ^ "?" ^ query) in
      check int "answered offline fleet remains readable" 200 status;
      check int "open count uses the same canonical answered fold" 1
        (Yojson.Safe.Util.member "open_count" body |> Yojson.Safe.Util.to_int);
      let status,body_all = wire_response ~router (path ^ "?include_resolved=true&" ^ query) in
      check int "fleet with include_resolved is readable" 200 status;
      let fleet_keepers =
        Yojson.Safe.Util.(body_all |> member "asks" |> to_list)
        |> List.map (fun row -> Yojson.Safe.Util.(row |> member "keeper" |> to_string))
      in
      check (list string) "fleet asks are sorted deterministically by keeper_name"
        ["alpha-asker"; name] fleet_keepers;
      Sys.remove (Keeper_ask_store.log_path ~base_path:base ~keeper_name:"alpha-asker");
      let original_log = Keeper_ask_store.log_path ~base_path:base ~keeper_name:name in
      let original_bytes = In_channel.with_open_bin original_log In_channel.input_all in
      let broken = Filename.concat (Filename.dirname original_log) "unreadable.jsonl" in
      Out_channel.with_open_bin broken (fun channel -> output_string channel "{}\n{}\n");
      Unix.chmod broken 0o600;
      let status,body = wire_response ~router (path ^ "?" ^ query) in
      check int "incomplete durable discovery is unavailable" 503 status;
      check bool "incomplete discovery cannot clear questions" true (Yojson.Safe.Util.member "asks" body=`Null);
      check string "503 response names the unreadable log path" broken
        Yojson.Safe.Util.(body |> member "error" |> member "path" |> to_string);
      check bool "503 error message includes the unreadable log path" true
        (String_util.contains_substring
           Yojson.Safe.Util.(body |> member "error" |> member "message" |> to_string)
           broken);
      check string "failed read never rewrites original answer bytes" original_bytes
        (In_channel.with_open_bin original_log In_channel.input_all);
      Sys.remove broken;
      let ready = Server_startup_state.snapshot () in
      Server_startup_state.For_testing.restore {ready with state_ready=false};
      let status,body = wire_response ~router (path ^ "?" ^ query) in
      check int "booting response is still an explicit observation" 200 status;
      check bool "booting observation marks state_ready=false" false
        Yojson.Safe.Util.(body |> member "state_ready" |> to_bool)))))

let () =
  Mirage_crypto_rng_unix.use_default ();
  Alcotest.run "Keeper Ask HTTP workspace"
    ["wire",[test_case "original questions bind to both workspace roots before lookup" `Quick
      test_original_questions_are_bound_to_receiving_workspace]]
