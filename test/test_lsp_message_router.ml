(* Lsp_jsonrpc.parse, which the router reads every server message with: a
   response's error carries ocamllsp's [data.exn] beside the bare message, and
   stays as it was without it. *)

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
    ]
;;
