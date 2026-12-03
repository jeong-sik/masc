(* Lsp_jsonrpc.parse, which the router reads every server message with: a
   response's error carries ocamllsp's [data.exn] beside the bare message, and
   stays as it was without it. Then the router's own reader stop. *)

let check_string = Alcotest.(check string)

let parse s = Lsp_jsonrpc.parse (Yojson.Safe.from_string s)

let test_an_error_carries_the_exception_under_data () =
  match
    parse
      {|{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"uncaught exception","data":{"exn":"Ocaml_typing.Magic_numbers.Cmi.Error(_)","backtrace":"Raised at ..."}}}|}
  with
  | Ok (Lsp_jsonrpc.Response { id = 2; outcome = Error msg }) ->
    check_string "message and exception" 
      "LSP error for request 2: uncaught exception (Ocaml_typing.Magic_numbers.Cmi.Error(_))"
      msg
  | _ -> Alcotest.fail "expected an error for id 2"
;;

let test_an_error_without_data_keeps_the_message () =
  match
    parse {|{"jsonrpc":"2.0","id":3,"error":{"code":-32601,"message":"Request \"Jump to definition\" failed."}}|}
  with
  | Ok (Lsp_jsonrpc.Response { id = 3; outcome = Error msg }) ->
    check_string "message alone"
      "LSP error for request 3: Request \"Jump to definition\" failed." msg
  | _ -> Alcotest.fail "expected an error for id 3"
;;

let test_data_without_exn_adds_nothing () =
  match
    parse {|{"jsonrpc":"2.0","id":4,"error":{"code":1,"message":"boom","data":{"other":1}}}|}
  with
  | Ok (Lsp_jsonrpc.Response { id = 4; outcome = Error msg }) ->
    check_string "message alone" "LSP error for request 4: boom" msg
  | _ -> Alcotest.fail "expected an error for id 4"
;;

(* The reader records its stop before it rejects what it owned, under the
   lock a new request registers under. A request that comes after the stop
   is refused at once and never written: nothing would read its answer, and
   it used to wait out the caller's whole deadline. *)
let test_a_request_after_the_reader_stopped_is_not_written () =
  Eio_main.run @@ fun env ->
  let mgr = Eio.Stdenv.process_mgr env in
  Eio.Switch.run @@ fun sw ->
  let stdin_r, stdin_w = Eio.Process.pipe ~sw mgr in
  let stdout_r, stdout_w = Eio.Process.pipe ~sw mgr in
  Eio.Flow.close stdout_w;
  let proc =
    Lsp_process_manager.borrowed ~lang_id:"python"
      ~to_server:(stdin_w :> Eio.Flow.sink_ty Eio.Std.r)
      ~from_server:(stdout_r :> Eio.Flow.source_ty Eio.Std.r)
  in
  let router = Lsp_message_router.create () in
  let stopped, record_stop = Eio.Promise.create () in
  Lsp_message_router.start_response_reader ~sw router proc
    ~on_exit:(Some (fun ~stop -> Eio.Promise.resolve record_stop stop))
    ~on_notification:(fun ~client_id:_ ~method_:_ _ -> ());
  (match Eio.Promise.await stopped with
   | Lsp_message_router.Output_ended -> ()
   | Lsp_message_router.Reader_failed reason ->
     Alcotest.failf "the reader stopped on %s, not on the end of output" reason);
  let promise, _cleanup =
    Lsp_message_router.send_request_cancellable router proc
      ~method_:"textDocument/definition" ~params:(`Assoc []) ~client_id:1
  in
  (match Eio.Promise.peek promise with
   | Some (Error (Lsp_message_router.Disconnected
                    { lang_id = _; stop = Lsp_message_router.Output_ended })) -> ()
   | Some (Error (Lsp_message_router.Disconnected
                    { lang_id = _; stop = Lsp_message_router.Reader_failed _ }
                 | Lsp_message_router.Answered_error _))
   | Some (Ok _) | None ->
     Alcotest.fail "a request after the reader stopped must already be rejected with that stop");
  Eio.Flow.close stdin_w;
  check_string "nothing was written for it" ""
    (Eio.Buf_read.parse_exn ~max_size:4096 Eio.Buf_read.take_all stdin_r)
;;

let () =
  Alcotest.run
    "lsp-message-router"
    [ ( "response error"
      , [ Alcotest.test_case "an error carries the exception under data" `Quick
            test_an_error_carries_the_exception_under_data
        ; Alcotest.test_case "an error without data keeps the message" `Quick
            test_an_error_without_data_keeps_the_message
        ; Alcotest.test_case "data without exn adds nothing" `Quick
            test_data_without_exn_adds_nothing
        ] )
    ; ( "reader stop"
      , [ Alcotest.test_case "a request after the reader stopped is not written" `Quick
            test_a_request_after_the_reader_stopped_is_not_written
        ] )
    ]
;;
