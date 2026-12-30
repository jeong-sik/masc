let contains_substring ~needle haystack =
  let n_len = String.length needle in
  let h_len = String.length haystack in
  if n_len = 0 then true
  else if n_len > h_len then false
  else
    let limit = h_len - n_len in
    let rec scan i =
      if i > limit then false
      else if String.equal (String.sub haystack i n_len) needle then true
      else scan (i + 1)
    in
    scan 0

(* -------------------------------------------------------------------------- *)
(* 1. Cli_args                                                                *)
(* -------------------------------------------------------------------------- *)

let empty_env _ = None

(* -------------------------------------------------------------------------- *)
(* 4. Cmd_executor                                                            *)
(* -------------------------------------------------------------------------- *)

let make_temp_dir () =
  let base = Filename.temp_file "masc_tui_app_test_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  base

let upload_header headers =
  List.find_map (fun header ->
    match String.split_on_char ':' header with
    | [ key; value ] when String.equal (String.lowercase_ascii key) "x-masc-upload-id" ->
        Some (String.trim value)
    | _ -> None) headers

let uploaded_file ~upload_id ~bytes =
  let digest = Agent_core_sha256.hex bytes in
  let id = "att_" ^ digest in
  `Assoc
    [ "ok", `Bool true
    ; "upload_id", `String upload_id
    ; "data", `Assoc
        [ "id", `String id
        ; "attachment_id", `String id
        ; "sha256", `String digest
        ; "url", `String ("/api/v1/attachments/" ^ id)
        ; "mime_type", `String "image/png"
        ; "kind", `String "image"
        ; "bytes", `Int (String.length bytes)
        ; "width", `Int 640
        ; "height", `Int 480
        ; "filename", `String "cap.png"
        ; "origin", `String "tool_capture"
        ; "created_at_unix", `Float 1234.
        ; "retention", `String "durable"
        ]
    ]

let with_loopback_exchange ?(on_headers = ignore) ?stream_capacity ~exchange run =
  let open Masc_tui_net in
  let open Masc_tui_app in
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener = Eio.Net.listen ~sw ~backlog:4 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port | `Unix _ -> Alcotest.fail "expected TCP listener" in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept () =
      Eio.Net.accept_fork ~sw listener
        ~on_error:(function End_of_file -> () | exn -> raise exn) (fun flow _ ->
        let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
        let request = Eio.Buf_read.line reader in
        let headers = Eio.Buf_read.lines reader |> Seq.take_while (fun s -> s <> "") |> List.of_seq in
        on_headers headers;
        let length = headers |> List.find_map (fun header ->
          match String.split_on_char ':' (String.lowercase_ascii header) with
          | ["content-length"; n] -> int_of_string_opt (String.trim n) | _ -> None) in
        let request_body = Option.fold ~none:"" ~some:(fun n -> Eio.Buf_read.take n reader) length in
        let response = match String.split_on_char ' ' request with
          | [meth; path; _] -> exchange ~meth ~path ~request_body
          | _ -> Alcotest.failf "unexpected HTTP request %s" request in
        match response with
        | None -> () (* Close after reading the complete request, without a response. *)
        | Some (status, body) ->
            let raw = Yojson.Safe.to_string body in
            Eio.Flow.copy_string (Printf.sprintf
              "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
              status (match status with 200 -> "OK" | 201 -> "Created" | _ -> "Unavailable") (String.length raw) raw) flow);
      accept () in
    accept ());
  let cli = match Cli_args.parse ~env:empty_env ~cwd:"/tmp" ["--port"; string_of_int port; "--no-auto-start"] with
    | Cli_args.Run cli -> cli | _ -> Alcotest.fail "expected fixture endpoint" in
  let io = Io_domain.start ~sw ~env in
  let worker = Worker_pool.create ~sw env#domain_mgr in
  let bus = Executor_bus.create_bus ?stream_capacity () in
  let exec = Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus ~bearer_token:None
    ~on_quit:ignore ~on_restart:ignore () in
  Fun.protect ~finally:(fun () -> Cmd_executor.shutdown exec) (fun () -> run env#clock bus exec)

