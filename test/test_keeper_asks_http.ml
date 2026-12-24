open Alcotest
open Masc

(* Long enough for every route here; a connection still open after it would
   stay open on a real socket too. *)
let connection_patience_s = 10.0

(* The two loops gluten-eio runs for one connection (gluten_eio.ml [IO_loop]),
   over a client that sends [raw] and then closes its side. The exchange ends
   only when httpun ends both sides. *)
let localhost_request_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct localhost request authority"

let format_headers headers =
  List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
  |> String.concat ""

let post ~clock ~body ~headers ~router target =
  Server_request_authority.with_current (localhost_request_authority ()) (fun () ->
    let output = Buffer.create 4096 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let raw = Printf.sprintf "POST %s HTTP/1.1\r\nHost: localhost:8935\r\n%sContent-Length: %d\r\n\r\n%s"
        target (format_headers headers) (String.length body) body in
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
    status, Yojson.Safe.from_string (String.sub raw (boundary+4) (String.length raw-boundary-4)))

let test_an_offline_keepers_question_is_answered_once () =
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
      ~operator_keepers:[ name ] (fun fx ->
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
      let admin_post =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
      in
      let clock = Eio.Stdenv.clock env in
      ignore (Keeper_registry.unregister_exact entry);
      let answer ?(choice_id="later") ask_id =
        let body = Yojson.Safe.to_string (`Assoc ["name",`String name;"ask_id",`String ask_id;
          "answers",`List [`Assoc ["question_id",`String "window";"response",
            `Assoc ["kind",`String "chose";"choice_ids",`List [`String choice_id]]]]]) in
        post ~clock ~body ~headers:admin_post ~router "/api/v1/keepers/ask-answer" in
      let status,_ = answer ~choice_id:"not-an-original-choice" ask.ask_id in
      check int "offline answers still validate the original choice" 400 status;
      let status,body = answer ask.ask_id in
      check int "offline original question is durably answered" 200 status;
      check bool "answer receipt marks recorded" true
        Yojson.Safe.Util.(body |> member "recorded" |> to_bool);
      check string "answer receipt names original ask" ask.ask_id
        Yojson.Safe.Util.(body |> member "ask_id" |> to_string);
      let status,body = answer ask.ask_id in
      check int "repeated offline answer retains canonical winner" 409 status;
      check string "duplicate answer reports answered state" "answered"
        Yojson.Safe.Util.(body |> member "state" |> to_string);
      check bool "duplicate answer preserves recorded=true" true
        Yojson.Safe.Util.(body |> member "recorded" |> to_bool);
      check string "duplicate answer preserves ask_id" ask.ask_id
        Yojson.Safe.Util.(body |> member "ask_id" |> to_string);
      let status,_ = answer "unknown-original-ask" in
      check int "offline admission still requires the original recorded ask" 404 status))))

let () =
  Mirage_crypto_rng_unix.use_default ();
  Alcotest.run "Keeper Ask answer route"
    ["wire",[test_case "an offline Keeper's question is answered once" `Quick
      test_an_offline_keepers_question_is_answered_once]]
