(** {!Mcp_server_eio_protocol} answers a caller [Auth_gate] admitted.

    Every request reaches the dispatcher with the principal the gate made, so
    refusing a request without a credential is the gate's job (see
    test_auth_gate). These cases pin that public and authenticated methods
    both answer an admitted caller.
*)

open Alcotest

module Mcp_eio = Masc.Mcp_server_eio
module Mcp_server = Masc.Mcp_server

let () = Mirage_crypto_rng_unix.use_default ()

let temp_dir () =
  let dir = Filename.temp_file "test_mcp_auth_gate_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path
    then
      if Sys.is_directory path
      then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  rm dir
;;

let request ~id ~method_ ?params () =
  let params_field =
    match params with
    | None -> []
    | Some p -> [ "params", p ]
  in
  Yojson.Safe.to_string
    (`Assoc
        ([ "jsonrpc", `String "2.0"
         ; "id", id
         ; "method", `String method_
         ]
         @ params_field))
;;

let has_result response =
  match response with
  | `Assoc fields -> Option.is_some (List.assoc_opt "result" fields)
  | _ -> false
;;

let setup_workspace () =
  let base_path = temp_dir () in
  base_path, Mcp_eio.For_testing.create_state ~base_path ()
;;

(* The dispatcher's answer to [request_str] from a Worker the gate admitted. *)
let run_request state request_str =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  Mcp_eio.handle_request
    ~sender:(Masc_test_deps.gate_principal "test-agent")
    ~clock ~sw state (Mcp_request_body.parse request_str)
;;

let tools_list_request id = request ~id ~method_:"tools/list" ~params:(`Assoc []) ()

let test_initialize_is_public () =
  let base_path, state = setup_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       let req =
         request
           ~id:(`Int 1)
           ~method_:"initialize"
           ~params:
             (`Assoc
                 [ ("protocolVersion", `String "2025-06-18")
                 ; ("capabilities", `Assoc [])
                 ; ( "clientInfo"
                   , `Assoc [ ("name", `String "test"); ("version", `String "1.0") ] )
                 ])
           ()
       in
       let response = run_request state req in
       check bool "initialize answers" true (has_result response))
;;

let test_server_discover_is_public () =
  let base_path, state = setup_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       let req =
         request
           ~id:(`String "discover-1")
           ~method_:"server/discover"
           ~params:
             (`Assoc
                [ "_meta", `Assoc
                    [ Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28"
                    ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc [] ] ])
           ()
       in
       let response = run_request state req in
       check bool "server/discover answers" true (has_result response))
;;

let test_tools_list_answers_an_admitted_caller () =
  let base_path, state = setup_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       let response = run_request state (tools_list_request (`Int 4)) in
       check bool "tools/list answers" true (has_result response))
;;

let () =
  run
    "MCP protocol auth gate"
    [ ( "public handlers"
      , [ test_case "initialize answers" `Quick test_initialize_is_public
        ; test_case "server/discover answers" `Quick test_server_discover_is_public
        ] )
    ; ( "authenticated handlers"
      , [ test_case "tools/list answers an admitted caller" `Quick
            test_tools_list_answers_an_admitted_caller
        ] )
    ]
;;
