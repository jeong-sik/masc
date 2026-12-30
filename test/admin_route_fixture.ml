open Alcotest
open Masc

let response router ~headers ~method_ ~path ~body =
  let authority =
    match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> fail "invalid fixture authority"
  in
  Server_request_authority.with_current authority (fun () ->
    let output = Buffer.create 512 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
    in
    let wire = Printf.sprintf "%s %s HTTP/1.1\r\nHost: localhost:8935\r\n%sContent-Length: %d\r\n\r\n%s"
      method_ path extra_headers (String.length body) body in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () = match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes = List.fold_left (fun total (iov:Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
          total+iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok bytes); drain ()
      | `Yield | `Close _ -> () in
    drain ();
    Buffer.contents output)

let request router ~headers ~method_ ~path ~body =
  match String.split_on_char ' ' (response router ~headers ~method_ ~path ~body) with
  | _ :: code :: _ -> code
  | _ -> fail "missing HTTP status"
