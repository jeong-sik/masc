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
module Server_keeper_chat_operation_runner = Server_keeper_chat_operation_runner
module Server_routes_http_keeper_stream = Server_routes_http_keeper_stream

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
  let close : Server_keeper_chat_operation_runner.run_close =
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
  ; fx : Masc_test_rbac_fixture.t
  ; headers : (string * string) list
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

(* The Owner never claims unless the test gives an [execute]: then it is
   ready and runs that executor instead of a model turn. *)
let with_server ?execute f =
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
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper_name ]
      @@ fun fx ->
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
        let runner =
          Server_keeper_chat_operation_runner.operation_runner ~state ~clock
            ~turn_reactions:(Server_slack_turn_reactions.start ~sw ~clock)
        in
        match execute with
        | None -> { runner with ready = (fun ~keeper_name:_ -> false) }
        | Some execute -> { runner with ready = (fun ~keeper_name:_ -> true); execute }
      in
      ignore
        (require_ok Keeper_owner_registry.install_error_to_string
           (Keeper_owner_registry.install_from_store ~sw ~operation_runner:(Some operation_runner)
              config));
      Server_auth.For_testing.restore_server_state (Some state);
      let headers =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let router = Server_routes_http_routes_dashboard.add_routes ~sw ~clock (Http.Router.create ()) in
      let connections = ref [] in
      Fun.protect
        ~finally:(fun () -> List.iter Httpun.Server_connection.shutdown !connections)
        (fun () ->
          f
            { router
            ; fx
            ; headers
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

let post ?headers ?(path = Route.path_prefix ^ keeper_name) server body =
  let headers = Option.value headers ~default:server.headers in
  let wire = { bytes = Buffer.create 1024; ended = false; changed = Eio.Condition.create () } in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Http.Router.dispatch server.router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
  in
  server.connections := connection :: !(server.connections);
  Eio.Fiber.fork ~sw:server.sw (fun () -> read_writes connection wire);
  let extra_headers =
    String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)
  in
  let raw =
    Printf.sprintf
      "POST %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sAccept: text/event-stream\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
      path extra_headers (String.length body) body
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
      (Server_routes_http_keeper_stream.For_testing.publish_operation_live_event ~base_path:server.base_path ~keeper_name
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
          ~text_response:Server_text ~delta:"visible answer" ()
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

let user_row server ~delivery_key content =
  match
    Keeper_chat_store.append_user_message_once ~base_dir:server.base_path ~keeper_name
      ~delivery_key ~content ()
  with
  | Ok (Appended { row_id } | Already_present { row_id }) -> row_id
  | Error detail -> fail detail
;;

let request_id name =
  match Keeper_chat_delivery_identity.Request_id.of_string name with
  | Ok id -> id
  | Error detail -> fail detail
;;

(* RFC D3 「operation 찾기」 2: a message re-sent under the id a snapshot
   gave attaches to that operation, and with other text it is refused. *)
let test_a_snapshot_id_attaches_to_its_operation () =
  with_server (fun server ->
    let first = post server (run_input ~run_id:"run-1" [ user ~id:"u1" (`String "hello") ]) in
    await server first "the first head" (fun () -> List.length (frames first) >= 2);
    let operation_id = operation_id_of_head first in
    let resend ~run_id ~id text = post server (run_input ~run_id [ user ~id (`String text) ]) in
    let attached what wire =
      await server wire (what ^ ": the head") (fun () -> List.length (frames wire) >= 1);
      check string (what ^ ": the same operation") operation_id (operation_id_of_head wire)
    in
    let conflicted what wire =
      await server wire (what ^ ": the end") (fun () -> wire.ended);
      check_types (what ^ ": one RUN_ERROR") [ "RUN_ERROR" ] wire;
      check string (what ^ ": idempotency_conflict") "idempotency_conflict"
        (member "code" (nth wire 0) |> to_string);
      check_run what (frames wire)
    in
    (* The operation id the first snapshot gave the message. *)
    let by_operation = resend ~run_id:"run-2" ~id:operation_id "hello" in
    attached "the operation id" by_operation;
    conflicted "the operation id, edited" (resend ~run_id:"run-3" ~id:operation_id "edited");
    (* The row id a snapshot gives once the turn wrote the user row. *)
    let row_id = user_row server ~delivery_key:(Operation (request_id operation_id)) "hello" in
    let by_row = resend ~run_id:"run-4" ~id:row_id "hello" in
    attached "the row id" by_row;
    conflicted "the row id, edited" (resend ~run_id:"run-5" ~id:row_id "edited");
    cancel server operation_id;
    List.iter
      (fun (what, wire) ->
        await server wire (what ^ ": the end") (fun () -> wire.ended);
        check_types (what ^ ": head, rows, end")
          [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] wire;
        check_run what (frames wire))
      [ "the operation id", by_operation; "the row id", by_row ];
    (* Settled, the operation keeps no input: its user row's text decides. *)
    let settled = resend ~run_id:"run-6" ~id:operation_id "hello" in
    attached "settled, the operation id" settled;
    await server settled "settled: the end" (fun () -> settled.ended);
    check_types "settled: head, rows, end at once"
      [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] settled;
    conflicted "settled, edited" (resend ~run_id:"run-7" ~id:operation_id "edited"))
;;

let page_row server row_id =
  match
    Keeper_chat_store.load_history_page_result ~base_dir:server.base_path ~keeper_name
      ~max_total:400 ()
  with
  | Error error -> fail (Keeper_chat_history_page.error_to_string error)
  | Ok { history_messages; _ } ->
    (match
       List.find_opt
         (fun (row : Keeper_chat_store.chat_message) -> String.equal row.id row_id)
         history_messages
     with
     | Some row -> row
     | None -> fail ("no row " ^ row_id))
;;

(* An ambient connector message: a user row written with no provenance. *)
let ambient_row server content =
  Keeper_chat_store.append_user_message ~base_dir:server.base_path ~keeper_name ~content ();
  match
    Keeper_chat_store.load_history_page_result ~base_dir:server.base_path ~keeper_name
      ~max_total:400 ()
  with
  | Error error -> fail (Keeper_chat_history_page.error_to_string error)
  | Ok { history_messages; _ } ->
    (match
       List.find_opt
         (fun (row : Keeper_chat_store.chat_message) -> String.equal row.content content)
         history_messages
     with
     | Some row -> row.id
     | None -> fail "the ambient row is not in the page")
;;

(* A user row no delivery wrote, or another kind of delivery wrote, has no
   operation to attach to: the run closes with the conversation and starts
   no turn. *)
let test_a_row_of_another_delivery_starts_no_turn () =
  with_server (fun server ->
    let connector =
      user_row server ~delivery_key:(Connector_message (request_id "connector-1"))
        "from a connector"
    in
    let ambient = ambient_row server "an ambient message" in
    List.iteri
      (fun index (what, row_id, text) ->
        let wire =
          post server
            (run_input ~run_id:(Printf.sprintf "run-%d" index) [ user ~id:row_id (`String text) ])
        in
        await server wire (what ^ ": the close") (fun () -> wire.ended);
        check_types (what ^ ": no turn") [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] wire;
        check bool (what ^ ": no operation in the head") true
          (member "metadata" (nth wire 0) = `Null);
        check_run what (frames wire))
      [ "a connector row", connector, "from a connector"
      ; "an ambient row", ambient, "an ambient message"
      ])
;;

let transcript_line server row_id =
  let path = Keeper_chat_store.chat_path ~base_dir:server.base_path ~keeper_name in
  let id_of line =
    match Yojson.Safe.from_string line with
    | `Assoc fields -> List.assoc_opt "id" fields
    | (_ : Yojson.Safe.t) -> None
  in
  let lines = String.split_on_char '\n' (In_channel.with_open_bin path In_channel.input_all) in
  match List.find_opt (fun line -> line <> "" && id_of line = Some (`String row_id)) lines with
  | Some line -> path, line
  | None -> fail ("no line for " ^ row_id)
;;

(* A user row holds its text redacted, and a settled operation keeps no
   input. A re-send of the same text, a secret in it, is compared with the
   row in that form and attaches, under the operation id with the text the
   client sent and under the row id with the text the snapshot gave. *)
let test_a_redacted_message_attaches_after_it_settles () =
  with_server (fun server ->
    let text = "deploy with sk-proj-abcdefghijklmnopqrstuvwxyz now" in
    let first = post server (run_input ~run_id:"run-1" [ user ~id:"u1" (`String text) ]) in
    await server first "the head" (fun () -> List.length (frames first) >= 2);
    let operation_id = operation_id_of_head first in
    let row_id = user_row server ~delivery_key:(Operation (request_id operation_id)) text in
    let written =
      match Yojson.Safe.from_string (snd (transcript_line server row_id)) with
      | `Assoc fields -> List.assoc_opt "content" fields
      | (_ : Yojson.Safe.t) -> None
    in
    (match written with
     | Some (`String content) ->
       check bool "the store wrote the row redacted" false
         (contains ~sub:"abcdefghijklmnopqrstuvwxyz" content)
     | Some (_ : Yojson.Safe.t) | None -> fail "the written row has no text");
    let stored = (page_row server row_id).content in
    cancel server operation_id;
    await server first "the first run's end" (fun () -> first.ended);
    List.iter
      (fun (what, id, sent) ->
        let wire = post server (run_input ~run_id:("run-" ^ what) [ user ~id (`String sent) ]) in
        await server wire (what ^ ": the end") (fun () -> wire.ended);
        check string (what ^ ": the same operation") operation_id (operation_id_of_head wire);
        check_types (what ^ ": head, rows, end")
          [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_FINISHED" ] wire;
        check_run what (frames wire))
      [ "operation-id", operation_id, text; "row-id", row_id, stored ])
;;

(* A row written before a secret was configured keeps the text as it was
   then. A re-send of the same text, redacted now, differs from it: masc
   refuses it as edited and runs no second turn (RFC D3, a change of the
   redaction settings). *)
let test_a_secret_added_after_the_row_refuses_a_resend () =
  with_server (fun server ->
    let secret = "agui-private-cobalt-river-value" in
    let text = "deploy with " ^ secret ^ " now" in
    let first = post server (run_input ~run_id:"run-1" [ user ~id:"u1" (`String text) ]) in
    await server first "the head" (fun () -> List.length (frames first) >= 2);
    let operation_id = operation_id_of_head first in
    let row_id = user_row server ~delivery_key:(Operation (request_id operation_id)) text in
    let written =
      match Yojson.Safe.from_string (snd (transcript_line server row_id)) with
      | `Assoc fields -> List.assoc_opt "content" fields
      | (_ : Yojson.Safe.t) -> None
    in
    check bool "the row keeps the value no secret named yet" true (written = Some (`String text));
    cancel server operation_id;
    await server first "the first run's end" (fun () -> first.ended);
    let token_file =
      Keeper_secret_redaction.ssh_remote_token_file ~base_path:server.base_path ~keeper_name
    in
    Fs_compat.mkdir_p (Filename.dirname token_file);
    Out_channel.with_open_bin token_file (fun channel -> Out_channel.output_string channel secret);
    let wire = post server (run_input ~run_id:"run-2" [ user ~id:operation_id (`String text) ]) in
    await server wire "the refusal" (fun () -> wire.ended);
    check_types "one RUN_ERROR" [ "RUN_ERROR" ] wire;
    check string "idempotency_conflict" "idempotency_conflict"
      (member "code" (nth wire 0) |> to_string);
    check_run "refused" (frames wire))
;;

(* The transcript index refuses the row while the route decides: the row id
   is on two user rows. The run gets one RUN_ERROR, store_unreadable, and no
   turn starts. *)
let test_an_unreadable_row_refuses_the_run () =
  with_server (fun server ->
    let ambient = ambient_row server "an ambient message" in
    let path, line = transcript_line server ambient in
    Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path (fun channel ->
      Out_channel.output_string channel (line ^ "\n"));
    let wire =
      post server (run_input ~run_id:"run-1" [ user ~id:ambient (`String "an ambient message") ])
    in
    await server wire "the refusal" (fun () -> wire.ended);
    check_types "one RUN_ERROR" [ "RUN_ERROR" ] wire;
    check string "store_unreadable" "store_unreadable" (member "code" (nth wire 0) |> to_string);
    check_run "refused" (frames wire))
;;

let await_promise server what promise =
  match Eio.Time.with_timeout server.real_clock 10.0 (fun () -> Ok (Eio.Promise.await promise)) with
  | Ok () -> ()
  | Error `Timeout -> failf "%s did not happen" what
;;

let exact server operation_id =
  let id = require_ok Fun.id (Keeper_owner.Chat_operation.Operation_id.of_string operation_id) in
  match
    require_ok Keeper_owner_registry.command_error_to_string
      (Keeper_owner_registry.exact_operation ~base_path:server.base_path ~keeper_name id)
  with
  | Some operation -> operation
  | None -> fail ("no operation " ^ operation_id)
;;

(* RFC D3 「operation 찾기」 for a batch member: two queued messages are
   claimed as one execution. A re-send under the second message's operation
   id attaches to that member, not to the execution, and ends when the
   batch settles. *)
let test_a_batch_member_attaches_and_ends_with_its_batch () =
  let before_claim, signal_before_claim = Eio.Promise.create () in
  let claim_ready, release_claim = Eio.Promise.create () in
  let claimed, signal_claimed = Eio.Promise.create () in
  let finish, release_finish = Eio.Promise.create () in
  let executions = ref 0 in
  let failed kind detail = Keeper_operation_runner.Operation_failed { kind; detail; issue = None; outcome_ref = None } in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    incr executions;
    ignore (Eio.Promise.try_resolve signal_before_claim () : bool);
    Eio.Promise.await claim_ready;
    match claim () with
    | Ok (Some (_ : Keeper_chat_operation.t)) ->
      ignore (Eio.Promise.try_resolve signal_claimed () : bool);
      Eio.Promise.await finish;
      failed Keeper_chat_operation.Turn_exception "the batch ends"
    | Ok None -> failed Keeper_chat_operation.No_queued_operation "nothing to claim"
    | Error error -> failed Keeper_chat_operation.Store_unavailable (Keeper_owner_error.error_to_string error)
  in
  with_server ~execute (fun server ->
    let first = post server (run_input ~run_id:"run-1" [ user ~id:"u1" (`String "first") ]) in
    await_promise server "the executor" before_claim;
    let second = post server (run_input ~run_id:"run-2" [ user ~id:"u2" (`String "second") ]) in
    await server first "the first head" (fun () -> List.length (frames first) >= 2);
    await server second "the second head" (fun () -> List.length (frames second) >= 2);
    let first_id = operation_id_of_head first and member_id = operation_id_of_head second in
    Eio.Promise.resolve release_claim ();
    await_promise server "the claim" claimed;
    let execution_of operation_id =
      match (exact server operation_id).batch_membership with
      | Some { execution_id; _ } -> Keeper_chat_operation.Operation_id.to_string execution_id
      | None -> fail (operation_id ^ " is not a batch member")
    in
    check string "the two messages run as one execution" (execution_of first_id)
      (execution_of member_id);
    let again = post server (run_input ~run_id:"run-3" [ user ~id:member_id (`String "second") ]) in
    await server again "the attached head" (fun () -> List.length (frames again) >= 1);
    check string "the member, not the execution" member_id (operation_id_of_head again);
    Eio.Promise.resolve release_finish ();
    await server again "the attached end" (fun () -> again.ended);
    check_types "attached: head, rows, end" [ "RUN_STARTED"; "MESSAGES_SNAPSHOT"; "RUN_ERROR" ] again;
    check_run "attached" (frames again);
    List.iter
      (fun (what, wire) ->
        await server wire (what ^ ": the end") (fun () -> wire.ended);
        check_run what (frames wire))
      [ "the first message", first; "the second message", second ];
    check int "one execution ran the batch" 1 !executions)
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

let test_rbac_enforces_keeper_private_mutate () =
  with_server (fun server ->
    let body = run_input ~run_id:"run-auth" [ user ~id:"u1" (`String "hello") ] in
    let worker_pat = Masc_test_rbac_fixture.pat_headers server.fx.worker_pat in
    let admin_pat = Masc_test_rbac_fixture.pat_headers server.fx.admin_pat in
    List.iter
      (fun (label, expected, wire) ->
        await server wire (label ^ ": response body") (fun () -> Option.is_some (json_body wire));
        check string label expected (status wire);
        check bool (label ^ ": not an event stream") false
          (contains ~sub:"text/event-stream" (fst (head_and_body wire))))
      [ "anonymous", "HTTP/1.1 401 Unauthorized", post ~headers:[] server body
      ; "worker PAT on operator keeper", "HTTP/1.1 403 Forbidden", post ~headers:worker_pat server body
      ; "admin PAT on operator keeper", "HTTP/1.1 403 Forbidden", post ~headers:admin_pat server body
      ])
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
        ; test_case "RBAC enforces Private_mutate on operator keeper" `Quick
            test_rbac_enforces_keeper_private_mutate
        ; test_case "a new operation runs from the snapshot to its end" `Quick
            test_a_new_operation_runs_from_snapshot_to_its_end
        ; test_case "the same message attaches; an edit conflicts" `Quick
            test_the_same_message_attaches_and_an_edit_conflicts
        ; test_case "a snapshot id attaches to its operation" `Quick
            test_a_snapshot_id_attaches_to_its_operation
        ; test_case "a row of another delivery starts no turn" `Quick
            test_a_row_of_another_delivery_starts_no_turn
        ; test_case "a redacted message attaches after it settles" `Quick
            test_a_redacted_message_attaches_after_it_settles
        ; test_case "an unreadable row refuses the run" `Quick test_an_unreadable_row_refuses_the_run
        ; test_case "a secret added after the row refuses a re-send" `Quick
            test_a_secret_added_after_the_row_refuses_a_resend
        ; test_case "a batch member attaches and ends with its batch" `Quick
            test_a_batch_member_attaches_and_ends_with_its_batch
        ; test_case "live thinking stays out; the text arrives" `Quick
            test_live_thinking_stays_out_and_text_arrives
        ; test_case "no turn closes with the conversation" `Quick test_no_turn_closes_with_the_conversation
        ] )
    ]
;;
