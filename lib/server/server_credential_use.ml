(* See the interface. *)

module Use = Authz_credential_use

let filename = "credential-use.json"

(* How much of the record a crash may lose. *)
let write_every_s = 300.

(* A header is bytes and the lists that show the name are JSON, so what is not
   text in it is replaced. *)
let client_of request =
  match Option.map String.trim (Http_server_eio.Request.header request "user-agent") with
  | None | Some "" -> None
  | Some name -> Some (Safe_ops.sanitize_text_utf8 name)
;;

(* A zone that cannot be trusted refuses every request, so no credential works
   while it is so. *)
let note ~zone ~now_ms request =
  match Server_request_authority.current (), Authz_zone.read zone with
  | None, (Ok (_ : Authz_zone.trusted) | Error (_ : Authz_zone.uncertain))
  | Some (_ : Server_request_authority.authority), Error (_ : Authz_zone.uncertain) -> ()
  | Some request_authority, Ok trusted ->
    let at_ms = now_ms () in
    Option.iter
      (fun credential ->
        Use.note (Authz_zone.uses zone) credential { Use.at_ms; client = client_of request })
      (Auth_gate.credential
         trusted
         ~now_ms:at_ms
         (Server_auth_gate_wrappers.gate_request ~request_authority request))
;;

let restore ~base_path zone =
  match Authz_local_operator.read_private_file ~base_path ~filename with
  | Error detail -> Error detail
  | Ok None -> Ok ()
  | Ok (Some text) -> Use.restore (Authz_zone.uses zone) text
;;

let start ~sw ~clock ~base_path ~now_ms zone =
  let uses = Authz_zone.uses zone in
  (match restore ~base_path zone with
   | Ok () -> ()
   | Error detail ->
     Log.Server.warn
       "%s was not read, so when each credential was last used starts empty: %s"
       filename
       detail);
  Use.start uses ~now_ms:(now_ms ());
  (* What the file holds, once this process wrote it. *)
  let written = ref None in
  let write () =
    Use.forget_unlisted uses (Authz_zone.snapshot zone).Authz_zone.state ~now_ms:(now_ms ());
    let text = Use.to_string uses in
    if not (Option.equal String.equal !written (Some text))
    then (
      match Authz_local_operator.write_private_file ~base_path ~filename text with
      | Ok (_ : string) -> written := Some text
      | Error error ->
        Log.Server.warn
          "%s was not written: %s"
          filename
          (Authz_local_operator.write_error_to_string error))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec now_and_then () =
      Eio.Time.sleep clock write_every_s;
      (* The switch is the one of the server, so what a write raises must not
         reach it. *)
      (match write () with
       | () -> ()
       | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
       | exception exn ->
         Log.Server.warn "%s was not written: %s" filename (Printexc.to_string exn));
      now_and_then ()
    in
    now_and_then ());
  Shutdown.register ~name:"credential_use" ~priority:24 write
;;
