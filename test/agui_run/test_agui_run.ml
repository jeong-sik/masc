(** The RunAgentInput route (RFC-agui-1-0-conformance D3).

    The step tests feed the response's step function the items its queue
    gets. The route tests post [/api/v1/ag-ui/keepers/:keeper] through the
    dashboard router over an httpun connection, with the server's operation
    runner made unready so an operation stays [Queued] until the test cancels
    it, and a mock clock that never moves, so no heartbeat or stall bound
    fires. Every response that opens a stream is checked against the AG-UI
    1.0 order rules and the schema copy. *)

open Alcotest
open Masc
open Agui_json_schema
module Http = Http_server_eio
module Route = Server_routes_http_agui_run
module Stream = Server_routes_http_keeper_stream

let () = Mirage_crypto_rng_unix.use_default ()

let keeper_name = "agui-run"
let thread_id = Ag_ui.keeper_thread_id keeper_name
let schema_path = "../../apps/fixtures/agui-1.0/schema.json"

let require_ok to_string = function
  | Ok value -> value
  | Error error -> fail (to_string error)
;;

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let member = Yojson.Safe.Util.member
let to_string = Yojson.Safe.Util.to_string
let frame_type json = member "type" json |> to_string

(* {1 The step} *)

let sent = function
  | Server_sse_pump.Skip -> `Skip
  | Send frame -> `Send frame
  | Send_last frame -> `Last frame
  | Stop -> `Stop
;;

let types_of_frames frames =
  match Agui_order.frames_of_sse frames with
  | Ok frames -> List.map (fun (_, json) -> frame_type json) frames
  | Error detail -> fail detail
;;

let thinking_block : Ag_ui.reasoning =
  { reasoning_run_id = "masc-run"
  ; reasoning_turn = 1
  ; response = { response_generation = 1; response_scope = 0 }
  ; block_index = 0
  }

let reasoning () = Ag_ui.reasoning_start ~thread_id thinking_block
let text_start = Ag_ui.text_message_start ~thread_id ~run_id:"masc-run" ~message_id:"m1" ~role:Assistant ()
let text_end = Ag_ui.text_message_end ~thread_id ~run_id:"masc-run" ~message_id:"m1" ()
let masc_end = Ag_ui.run_finished ~thread_id ~run_id:"masc-run" ~outcome:Run_succeeded ()
let thinking name = Ag_ui.custom ~thread_id ~run_id:"masc-run" ~name `Null

let run_id_of_last frames =
  match Agui_order.frames_of_sse frames with
  | Ok frames -> List.rev frames |> List.hd |> snd |> member "runId" |> to_string
  | Error detail -> fail detail
;;

let test_live_frames_leave_thinking_out () =
  let step = Route.For_testing.step ~run_id:"client-run" Live_frames in
  check bool "a text frame goes" true
    (match sent (step (Live text_start)) with `Send _ -> true | `Skip | `Last _ | `Stop -> false);
  List.iter
    (fun (label, event) ->
      check bool (label ^ " is not sent") true
        (match sent (step (Live event)) with `Skip -> true | `Send _ | `Last _ | `Stop -> false))
    [ "REASONING_START", reasoning ()
    ; "masc.KEEPER_THINKING_SNAPSHOT", thinking Keeper_thinking_snapshot
    ; "masc.KEEPER_THINKING_SIGNATURE_DELTA", thinking Keeper_thinking_signature_delta
    ];
  match sent (step (Live masc_end)) with
  | `Last frames -> check string "the run's end names the client's run" "client-run" (run_id_of_last frames)
  | `Skip | `Send _ | `Stop -> fail "the run's end is not the last frame"
;;

let test_the_heartbeat_end_closes_only_seen_items () =
  let step = Route.For_testing.step ~run_id:"client-run" Live_frames in
  let close : Stream.run_close =
    { item_ends = [ text_end; Ag_ui.reasoning_end ~thread_id thinking_block ]; run_end = masc_end }
  in
  match sent (step (Run_end close)) with
  | `Last frames ->
    check (list string) "the text's end, then the run's" [ "TEXT_MESSAGE_END"; "RUN_FINISHED" ]
      (types_of_frames frames);
    check string "the run's end names the client's run" "client-run" (run_id_of_last frames)
  | `Skip | `Send _ | `Stop -> fail "the run's end is not the last frame"
;;

let test_an_attached_response_sends_rows_then_the_end () =
  let rows () = [ Ag_ui.messages_snapshot [ User_message { id = "row-1"; content = "hi" } ] ] in
  let step = Route.For_testing.step ~run_id:"client-run" (Settled_rows rows) in
  check bool "a live text frame is not sent" true
    (match sent (step (Live text_start)) with `Skip -> true | `Send _ | `Last _ | `Stop -> false);
  let ends =
    [ "the live end", step (Live masc_end)
    ; "the heartbeat end", step (Run_end { item_ends = [ text_end ]; run_end = masc_end })
    ]
  in
  List.iter
    (fun (label, step) ->
      match sent step with
      | `Last frames ->
        check (list string) (label ^ ": the snapshot, then the run's end")
          [ "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] (types_of_frames frames);
        check string (label ^ " names the client's run") "client-run" (run_id_of_last frames)
      | `Skip | `Send _ | `Stop -> fail (label ^ " is not the last frame"))
    ends
;;

(* {1 The snapshot} *)

let with_base_dir f =
  let base_dir = Filename.temp_dir "agui-run-snapshot" "" in
  Fun.protect ~finally:(fun () -> remove_tree base_dir) (fun () -> f base_dir)
;;

let snapshot_messages frame =
  match (frame : Ag_ui.event :> Keeper_chat_wire.Keeper_chat_wire_t.frame) with
  | Messages_snapshot { messages; _ } ->
    List.map (fun json -> member "id" json |> to_string, member "content" json |> to_string) messages
  | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _ | Text_message_content _
  | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _
  | Reasoning_message_content _ | Reasoning_message_end _ | Reasoning_end _ | Tool_call_start _
  | Tool_call_args _ | Tool_call_end _ | Custom _ -> fail "not a MESSAGES_SNAPSHOT"
;;

let test_the_user_message_goes_under_the_operation_id_until_its_row () =
  with_base_dir (fun base_dir ->
    let id = "agui-0123456789abcdef0123456789abcdef" in
    let operation_id = require_ok Fun.id (Keeper_chat_operation.Operation_id.of_string id) in
    let pending = Some { Route.For_testing.operation_id; text = "hello" } in
    let snapshot () =
      require_ok Fun.id (Route.For_testing.snapshot ~base_path:base_dir ~keeper_name pending)
      |> snapshot_messages
    in
    check (list (pair string string)) "no row yet: the operation id" [ id, "hello" ] (snapshot ());
    let request_id = require_ok Fun.id (Keeper_chat_delivery_identity.Request_id.of_string id) in
    ignore
      (require_ok Fun.id
         (Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
            ~delivery_key:(Operation request_id) ~content:"hello" ())
       : Keeper_chat_store.append_once_result);
    match snapshot () with
    | [ (row_id, "hello") ] ->
      check bool "the row replaces it, under the row id" false (String.equal row_id id)
    | messages -> failf "expected the one user row, got %d messages" (List.length messages))
;;

(* {1 The route} *)

type wire =
  { bytes : Buffer.t
  ; mutable ended : bool
  ; changed : Eio.Condition.t
  }

let read_writes connection wire =
  let rec loop () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let written =
        List.fold_left
          (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
            Buffer.add_string wire.bytes (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
            total + iov.len)
          0 iovecs
      in
      Httpun.Server_connection.report_write_result connection (`Ok written);
      Eio.Condition.broadcast wire.changed;
      loop ()
    | `Yield ->
      let more, wake = Eio.Promise.create () in
      Httpun.Server_connection.yield_writer connection (Eio.Promise.resolve wake);
      Eio.Promise.await more;
      loop ()
    | `Close _ ->
      wire.ended <- true;
      Eio.Condition.broadcast wire.changed
  in
  loop ()
;;

let head_and_body wire =
  let raw = Buffer.contents wire.bytes in
  let rec find index =
    if index + 4 > String.length raw then None
    else if String.sub raw index 4 = "\r\n\r\n" then Some index
    else find (index + 1)
  in
  match find 0 with
  | None -> raw, ""
  | Some stop -> String.sub raw 0 stop, String.sub raw (stop + 4) (String.length raw - stop - 4)
;;

let frames wire =
  match Agui_order.frames_of_sse (snd (head_and_body wire)) with
  | Ok frames -> List.map snd frames
  | Error detail -> fail detail
;;

type server =
  { router : Http.Router.t
  ; token : string
  ; base_path : string
  ; sw : Eio.Switch.t
  ; real_clock : float Eio.Time.clock_ty Eio.Resource.t
  ; connections : Httpun.Server_connection.t list ref
      (** Shut down when the test ends: a JSON response leaves its connection
          open, and its reader fiber would keep the switch from finishing. *)
  }

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"
;;

let with_server f =
  let base_path = Filename.temp_dir "agui-run-http" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Fs_compat.clear_fs ();
      remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run
      @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      let config = Mcp_server.workspace_config state in
      ignore (Workspace.init config ~agent_name:None);
      let meta =
        require_ok Fun.id
          (Masc_test_deps.meta_of_json_fixture
             (`Assoc [ "name", `String keeper_name; "trace_id", `String "agui-run-trace" ]))
      in
      require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta);
      let clock = (Eio_mock.Clock.make () :> float Eio.Time.clock_ty Eio.Resource.t) in
      let operation_runner =
        { (Stream.operation_runner ~state ~clock) with ready = (fun ~keeper_name:_ -> false) }
      in
      ignore
        (require_ok Keeper_owner_registry.install_error_to_string
           (Keeper_owner_registry.install_from_store ~sw ~operation_runner:(Some operation_runner)
              config));
      Server_auth.For_testing.restore_server_state (Some state);
      Auth.save_auth_config base_path
        { Masc_domain.default_auth_config with enabled = true; require_token = true };
      let token =
        fst
          (require_ok Masc_domain.masc_error_to_string
             (Auth.create_token base_path ~agent_name:"agui-operator" ~role:Masc_domain.Admin))
      in
      let router = Server_routes_http_routes_dashboard.add_routes ~sw ~clock (Http.Router.create ()) in
      let connections = ref [] in
      Fun.protect
        ~finally:(fun () -> List.iter Httpun.Server_connection.shutdown !connections)
        (fun () ->
          f
            { router
            ; token
            ; base_path
            ; sw
            ; real_clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t)
            ; connections
            }))
;;

let await server wire what ready =
  match
    Eio.Time.with_timeout server.real_clock 10.0 (fun () ->
      let rec loop () =
        if ready () then Ok () else (Eio.Condition.await_no_mutex wire.changed; loop ())
      in
      loop ())
  with
  | Ok () -> ()
  | Error `Timeout -> failf "%s did not happen" what
;;

let post ?(path = Route.path_prefix ^ keeper_name) server body =
  let wire = { bytes = Buffer.create 1024; ended = false; changed = Eio.Condition.create () } in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Http.Router.dispatch server.router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
  in
  server.connections := connection :: !(server.connections);
  Eio.Fiber.fork ~sw:server.sw (fun () -> read_writes connection wire);
  let raw =
    Printf.sprintf
      "POST %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nAuthorization: Bearer %s\r\nAccept: text/event-stream\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
      path server.token (String.length body) body
  in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    ignore (Httpun.Server_connection.read connection input ~off:0 ~len:(Bigstringaf.length input) : int));
  wire
;;

let user ~id content = `Assoc [ "id", `String id; "role", `String "user"; "content", content ]

let run_input ?(thread = thread_id) ~run_id messages =
  Yojson.Safe.to_string
    (`Assoc [ "threadId", `String thread; "runId", `String run_id; "messages", `List messages ])
;;

let status wire = fst (head_and_body wire) |> String.split_on_char '\r' |> List.hd

let schema =
  lazy
    (let parse text =
       match Json_value.parse text with
       | Ok value -> value
       | Error error -> fail (Json_value.parse_error_to_string error)
     in
     match Json_schema.compile (parse (In_channel.with_open_bin schema_path In_channel.input_all)) with
     | Error error -> fail (Json_schema.compile_error_to_string error)
     | Ok schema ->
       (match Json_schema.find_def schema "Event" with
        | Some def -> def, parse
        | None -> fail "the schema copy has no Event"))
;;

(* The response is a complete AG-UI 1.0 run whose frames are all 1.0 events. *)
let check_run label frames =
  (match Agui_order.check frames with
   | Ok () -> ()
   | Error { index; rule } ->
     failf "%s: frame %d breaks %s" label index (Agui_order.rule_to_string rule));
  let def, parse = Lazy.force schema in
  List.iteri
    (fun index frame ->
      match Json_schema.validate_def def (parse (Yojson.Safe.to_string frame)) with
      | [] -> ()
      | violation :: _ -> failf "%s: frame %d is not a 1.0 event at %s" label index violation.at)
    frames
;;

let check_types label expected wire =
  check (list string) label expected (List.map frame_type (frames wire))
;;

let nth wire index = List.nth (frames wire) index

let operation_id_of_head wire =
  nth wire 0 |> member "metadata" |> member "masc" |> member "operationId" |> to_string
;;

let last_message snapshot =
  match member "messages" snapshot with
  | `List messages ->
    let last = List.nth messages (List.length messages - 1) in
    member "id" last |> to_string, member "role" last |> to_string, member "content" last |> to_string
  | _ -> fail "the snapshot has no message list"
;;

let cancel server operation_id =
  let id = require_ok Fun.id (Keeper_owner.Chat_operation.Operation_id.of_string operation_id) in
  ignore
    (require_ok Keeper_owner_registry.command_error_to_string
       (Keeper_owner_registry.cancel_queued_operation ~base_path:server.base_path ~keeper_name id)
     : Keeper_chat_operation.t)
;;

(* A refusal is a whole JSON response on a connection that stays open, so the
   test waits for its body, not for the close. *)
let contains ~sub text =
  let n = String.length sub in
  let rec at index =
    index + n <= String.length text && (String.sub text index n = sub || at (index + 1))
  in
  at 0
;;

let json_body wire =
  match Yojson.Safe.from_string (snd (head_and_body wire)) with
  | json -> Some json
  | exception Yojson.Json_error _ -> None
;;

let test_a_refused_body_gets_400_and_no_stream () =
  with_server (fun server ->
    List.iter
      (fun (label, expected, wire) ->
        await server wire (label ^ ": the response body") (fun () -> Option.is_some (json_body wire));
        check string label expected (status wire);
        check bool (label ^ ": not an event stream") false
          (contains ~sub:"text/event-stream" (fst (head_and_body wire)));
        match json_body wire with
        | Some json ->
          check bool (label ^ ": an error message") true
            (Option.is_some (Yojson.Safe.Util.to_string_option (member "error" json |> member "message")))
        | None -> fail (label ^ ": no JSON body"))
      [ ( "another thread", "HTTP/1.1 400 Bad Request"
        , post server (run_input ~thread:"keeper:other" ~run_id:"r" [ user ~id:"u1" (`String "hi") ]) )
      ; "not JSON", "HTTP/1.1 400 Bad Request", post server "not json"
      ; ( "no Keeper name", "HTTP/1.1 404 Not Found"
        , post ~path:(Route.path_prefix ^ "a/b") server (run_input ~run_id:"r" []) )
      ])
;;

let test_a_new_operation_runs_from_snapshot_to_its_end () =
  with_server (fun server ->
    let wire = post server (run_input ~run_id:"run-1" [ user ~id:"u1" (`String "hello") ]) in
    await server wire "the head and the snapshot" (fun () -> List.length (frames wire) >= 2);
    check string "200" "HTTP/1.1 200 OK" (status wire);
    let head = nth wire 0 in
    check string "RUN_STARTED names the client's run" "run-1" (member "runId" head |> to_string);
    check string "and the Keeper's thread" thread_id (member "threadId" head |> to_string);
    let operation_id = operation_id_of_head wire in
    check (triple string string string) "the snapshot ends with the message under the operation id"
      (operation_id, "user", "hello") (last_message (nth wire 1));
    cancel server operation_id;
    await server wire "the run's end" (fun () -> wire.ended);
    check_types "head, snapshot, end" [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] wire;
    check string "the end names the client's run" "run-1" (member "runId" (nth wire 2) |> to_string);
    check_run "new operation" (frames wire))
;;

let test_the_same_message_attaches_and_an_edit_conflicts () =
  with_server (fun server ->
    let first = post server (run_input ~run_id:"run-1" [ user ~id:"u1" (`String "hello") ]) in
    await server first "the first head" (fun () -> List.length (frames first) >= 2);
    let operation_id = operation_id_of_head first in
    let again = post server (run_input ~run_id:"run-2" [ user ~id:"u1" (`String "hello") ]) in
    await server again "the second head" (fun () -> List.length (frames again) >= 1);
    check string "the same operation" operation_id (operation_id_of_head again);
    let edited = post server (run_input ~run_id:"run-3" [ user ~id:"u1" (`String "edited") ]) in
    await server edited "the conflict" (fun () -> edited.ended);
    check_types "one RUN_ERROR" [ "RUN_ERROR" ] edited;
    check string "idempotency_conflict" "idempotency_conflict" (member "code" (nth edited 0) |> to_string);
    check_run "edited" (frames edited);
    cancel server operation_id;
    await server again "the attached end" (fun () -> again.ended);
    check_types "attached: head, then the rows and the end" [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] again;
    check (triple string string string) "the attached snapshot has the message under the operation id"
      (operation_id, "user", "hello") (last_message (nth again 1));
    check string "the attached end names its own run" "run-2" (member "runId" (nth again 2) |> to_string);
    check_run "attached" (frames again);
    let settled = post server (run_input ~run_id:"run-4" [ user ~id:"u1" (`String "hello") ]) in
    await server settled "the settled response" (fun () -> settled.ended);
    check_types "settled: head, snapshot, end at once" [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] settled;
    check string "cancelled" "cancelled" (nth settled 2 |> member "outcome" |> member "type" |> to_string);
    check_run "settled" (frames settled))
;;

(* RFC D3 「reasoning」: a new operation's thinking delta, thinking snapshot
   and signature reach the live sink, and the external response carries
   none of them while the assistant text arrives. *)
let test_live_thinking_stays_out_and_text_arrives () =
  with_server (fun server ->
    let wire = post server (run_input ~run_id:"run-1" [ user ~id:"u1" (`String "hello") ]) in
    await server wire "the head and the snapshot" (fun () -> List.length (frames wire) >= 2);
    let operation_id = operation_id_of_head wire in
    let thinking_run_id = "masc-run" in
    let block : Ag_ui.reasoning =
      { reasoning_run_id = thinking_run_id
      ; reasoning_turn = 1
      ; response = { response_generation = 1; response_scope = 0 }
      ; block_index = 0
      }
    in
    let secret = "hidden-thought-7f3a" in
    let thinking name value = Ag_ui.custom ~thread_id ~run_id:thinking_run_id ~name value in
    let text_id = "keeper-message-masc-run-1-0" in
    List.iter
      (Stream.For_testing.publish_operation_live_event ~base_path:server.base_path ~keeper_name
         ~operation_id ~position:None)
      [ Ag_ui.reasoning_start ~thread_id block
      ; Ag_ui.reasoning_message_start ~thread_id block
      ; Ag_ui.reasoning_message_content ~thread_id ~delta:secret block
      ; Ag_ui.reasoning_message_end ~thread_id block
      ; Ag_ui.reasoning_end ~thread_id block
      ; thinking Keeper_thinking_snapshot (`Assoc [ "text", `String secret ])
      ; thinking Keeper_thinking_signature_delta (`Assoc [ "bytes", `Int 64 ])
      ; Ag_ui.text_message_start ~thread_id ~run_id:thinking_run_id ~message_id:text_id
          ~role:Assistant ()
      ; Ag_ui.text_message_content ~thread_id ~run_id:thinking_run_id ~message_id:text_id
          ~delta:"visible answer" ()
      ; Ag_ui.text_message_end ~thread_id ~run_id:thinking_run_id ~message_id:text_id ()
      ];
    await server wire "the text's end" (fun () -> List.length (frames wire) >= 5);
    cancel server operation_id;
    await server wire "the run's end" (fun () -> wire.ended);
    check_types "head, snapshot, the text, end"
      [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "TEXT_MESSAGE_START"; "TEXT_MESSAGE_CONTENT"
      ; "TEXT_MESSAGE_END"; "RUN_FINISHED" ]
      wire;
    check string "the text arrives" "visible answer" (member "delta" (nth wire 3) |> to_string);
    let body = snd (head_and_body wire) in
    check bool "no thinking text on the wire" false (contains ~sub:secret body);
    check bool "no thinking CUSTOM on the wire" false (contains ~sub:"KEEPER_THINKING" body);
    check_run "live" (frames wire))
;;

let test_no_turn_closes_with_the_conversation () =
  with_server (fun server ->
    let none = post server (run_input ~run_id:"run-1" []) in
    await server none "the close" (fun () -> none.ended);
    check_types "no user message" [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] none;
    check_run "no user message" (frames none);
    let image =
      `List [ `Assoc [ "type", `String "image"; "source", `Assoc [ "type", `String "url"; "value", `String "https://example.invalid/a.png" ] ] ]
    in
    let image_only = post server (run_input ~run_id:"run-2" [ user ~id:"u2" image ]) in
    await server image_only "the close" (fun () -> image_only.ended);
    check_types "image only" [ "RUN_STARTED"; "CUSTOM"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] image_only;
    let notice = nth image_only 1 in
    check string "masc.KEEPER_INPUT_PART_SKIPPED" "masc.KEEPER_INPUT_PART_SKIPPED" (member "name" notice |> to_string);
    check string "names the client's message" "u2" (notice |> member "value" |> member "messageId" |> to_string);
    check_run "image only" (frames image_only))
;;

let () =
  run "agui_run"
    [ ( "step"
      , [ test_case "live frames leave thinking out" `Quick test_live_frames_leave_thinking_out
        ; test_case "the heartbeat end closes only items the client saw" `Quick
            test_the_heartbeat_end_closes_only_seen_items
        ; test_case "an attached response sends the rows, then the end" `Quick
            test_an_attached_response_sends_rows_then_the_end
        ] )
    ; ( "snapshot"
      , [ test_case "the user message goes under the operation id until its row" `Quick
            test_the_user_message_goes_under_the_operation_id_until_its_row
        ] )
    ; ( "route"
      , [ test_case "a refused body gets 400 and no stream" `Quick test_a_refused_body_gets_400_and_no_stream
        ; test_case "a new operation runs from the snapshot to its end" `Quick
            test_a_new_operation_runs_from_snapshot_to_its_end
        ; test_case "the same message attaches; an edit conflicts" `Quick
            test_the_same_message_attaches_and_an_edit_conflicts
        ; test_case "live thinking stays out; the text arrives" `Quick
            test_live_thinking_stays_out_and_text_arrives
        ; test_case "no turn closes with the conversation" `Quick test_no_turn_closes_with_the_conversation
        ] )
    ]
;;
