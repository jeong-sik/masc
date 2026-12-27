(* See the interface. *)

let link_failure ~base_path = function
  | 404 ->
    Printf.sprintf
      "the server has no local operator sign-in: %s is missing. masc auth rotate-local-key writes \
       a new one."
      (Authz_local_operator.key_path ~base_path)
  | 401 ->
    Printf.sprintf
      "the server refused the key in %s as not the key it holds."
      (Authz_local_operator.key_path ~base_path)
  | 403 -> "the server refused the local operator: it is disabled or no longer an Admin."
  | 503 -> "the server cannot read its accounts now. Try again in a moment."
  | status -> Printf.sprintf "the server answered HTTP %d." status
;;

let code_of_body body =
  match Yojson.Safe.from_string body with
  | `Assoc fields ->
    (match List.assoc_opt "code" fields with
     | Some (`String code) when not (String.equal (String.trim code) "") -> Ok code
     | Some (_ : Yojson.Safe.t) | None -> Error "the server's answer holds no code")
  | (_ : Yojson.Safe.t) -> Error "the server's answer is not a JSON object"
  | exception Yojson.Json_error (_ : string) -> Error "the server's answer is not JSON"
;;

(* No Origin header: the route takes a request without one, and a server with
   a public base URL would count this loopback origin as another origin. *)
let request_link ~clock ~origin ~base_path ~page =
  let open Result.Syntax in
  let* key =
    Authz_local_operator.read_key ~base_path
    |> Result.map_error (fun error ->
      let reason = Authz_local_operator.verify_error_to_string error in
      match error with
      | Authz_local_operator.Key_absent ->
        reason ^ ". masc auth rotate-local-key writes a new one."
      | Authz_local_operator.Key_unreadable (_ : string) | Authz_local_operator.Key_mismatch ->
        "cannot read the local operator key: " ^ reason)
  in
  let* response =
    Masc_http_client.post_response_sync
      ~clock
      ~timeout_sec:Masc_http_client.default_request_timeout_sec
      ~url:(origin ^ Login_routes.local_login_links_path)
      ~headers:[ "content-type", "application/json" ]
      ~body:(Yojson.Safe.to_string (`Assoc [ "key", `String key ]))
      ()
    |> Result.map_error (fun detail -> Printf.sprintf "the server on %s did not answer (%s)." origin detail)
  in
  match response.Masc_http_client.status with
  | 200 ->
    let* code = code_of_body response.body in
    Ok (origin ^ Dashboard_page.link_path page ~code)
  | status ->
    let reason = link_failure ~base_path status in
    Error
      (match Masc.Refusal_sentence.of_body response.body with
       | Some said -> Printf.sprintf "%s (the server said: %s)" reason said
       | None -> reason)
;;

let system_name () =
  match Executable_path.absolute_on_path "uname" with
  | None -> None
  | Some uname ->
    (match Unix.open_process_args_in uname [| uname; "-s" |] with
     | exception Unix.Unix_error ((_ : Unix.error), (_ : string), (_ : string)) -> None
     | channel ->
       let name = String.trim (In_channel.input_all channel) in
       (match Unix.close_process_in channel with
        | Unix.WEXITED 0 -> Some name
        | Unix.WEXITED (_ : int) | Unix.WSIGNALED (_ : int) | Unix.WSTOPPED (_ : int) -> None))
;;

(* [open] is macOS's opener; elsewhere the same name can be another program
   (openvt on Debian), so other systems use [xdg-open]. *)
let opener () =
  match system_name () with
  | Some "Darwin" -> Executable_path.absolute_on_path "open"
  | Some (_ : string) | None -> Executable_path.absolute_on_path "xdg-open"
;;

let opener_wait_s = 5.0
let opener_poll_s = 0.1

(* The opener gets no terminal. [xdg-open] can stay until the browser exits,
   so one still running after [opener_wait_s] is taken as having opened it. *)
let open_in_browser path =
  match opener () with
  | None -> Error "no browser opener (open on macOS, xdg-open elsewhere) is on PATH"
  | Some opener ->
    let devnull = Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 in
    Fun.protect
      ~finally:(fun () -> Unix.close devnull)
      (fun () ->
        match Unix.create_process opener [| opener; path |] devnull devnull devnull with
        | exception Unix.Unix_error (error, call, (_ : string)) ->
          Error (Printf.sprintf "%s: %s" call (Unix.error_message error))
        | pid ->
          let rec wait waited =
            match Unix.waitpid [ Unix.WNOHANG ] pid with
            | 0, (_ : Unix.process_status) ->
              if waited >= opener_wait_s
              then Ok ()
              else (
                Unix.sleepf opener_poll_s;
                wait (waited +. opener_poll_s))
            | (_ : int), Unix.WEXITED 0 -> Ok ()
            | (_ : int), Unix.WEXITED status -> Error (Printf.sprintf "%s exited %d" opener status)
            | (_ : int), (Unix.WSIGNALED signal | Unix.WSTOPPED signal) ->
              Error (Printf.sprintf "%s stopped by signal %d" opener signal)
            | exception Unix.Unix_error (error, call, (_ : string)) ->
              Error (Printf.sprintf "%s: %s" call (Unix.error_message error))
          in
          wait 0.0)
;;

let run ~base_path ~port ~page =
  match
    Result.bind (Masc_cli_owner_upgrade.confirmed_origin ~base_path ~port) (fun origin ->
      Masc_cli_owner_upgrade.with_http (fun (_ : Eio.Switch.t) clock ->
        request_link ~clock ~origin ~base_path ~page))
  with
  | Error reason ->
    Printf.eprintf "masc dashboard: %s\n%!" reason;
    1
  | Ok link ->
    (* The terminal is the person's own; the link shown here is the way in
       when no browser opens. *)
    Printf.printf "Sign-in link for the dashboard (works once, for two minutes):\n  %s\n%!" link;
    (match
       Result.bind
         (Authz_local_operator.write_link_page ~base_path ~url:link
          |> Result.map_error Authz_local_operator.write_error_to_string)
         open_in_browser
     with
     | Ok () ->
       (* The opener can succeed without a dashboard: a snap or Flatpak
          browser cannot read a hidden directory, and .html may open in an
          editor. *)
       print_endline
         "Handed it to your browser. If no dashboard appears, or the page says the browser \
          kept no sign-in (Safari on http://), open the link above in Chrome or Firefox."
     | Error detail ->
       Printf.printf
         "Could not open a browser (%s). Open the link above in Chrome or Firefox on this \
          computer.\n%!"
         detail);
    0
;;

open Cmdliner

let cmd =
  let doc = "Open this computer's dashboard in a browser, signed in as the local operator." in
  let man =
    [ `S Manpage.s_description
    ; `P
        "Turns the workspace's local operator key into a sign-in link that works once, for two \
         minutes, prints it and opens it. The server of the workspace must be running on this \
         computer. People on other computers sign in with an invitation instead."
    ]
  in
  let page =
    let choices = List.map (fun page -> Dashboard_page.name page, page) Dashboard_page.all in
    Arg.(value & opt (enum choices) Dashboard_page.Home
      & info ["page"] ~docv:"PAGE"
          ~doc:(Printf.sprintf "The dashboard page the link opens after sign-in: %s."
                  (Arg.doc_alts_enum choices)))
  in
  Cmd.v (Cmd.info "dashboard" ~doc ~man)
    Term.(const (fun base_path port page -> run ~base_path ~port ~page)
          $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ page)
