open Masc_desktop_chat

type server = {
  base_uri : Uri.t;
  token : string;
}

let is_unreserved byte =
  (byte >= 'A' && byte <= 'Z')
  || (byte >= 'a' && byte <= 'z')
  || (byte >= '0' && byte <= '9')
  || byte = '-' || byte = '.' || byte = '_' || byte = '~'

let encode text =
  let encoded = Buffer.create (String.length text) in
  String.iter
    (fun byte ->
      if is_unreserved byte then Buffer.add_char encoded byte
      else Buffer.add_string encoded (Printf.sprintf "%%%02X" (Char.code byte)))
    text;
  Buffer.contents encoded

(* Built as a string: Uri.with_path decodes the path and encodes it again
   by its own rules, which sent a ":" out bare. Uri.path gives the base
   path already encoded. *)
let target server ?(query = []) segments =
  let base = Uri.path server.base_uri in
  let base = if String.ends_with ~suffix:"/" base then String.sub base 0 (String.length base - 1) else base in
  let path = String.concat "/" (base :: List.map encode segments) in
  match query with
  | [] -> path
  | _ :: _ -> path ^ "?" ^ String.concat "&" (List.map (fun (name, value) -> encode name ^ "=" ^ encode value) query)

let headers server ~accept = [ ("authorization", "Bearer " ^ server.token); ("accept", accept) ]

let unreachable error = Error (Chat_operation.Unreachable (Piaf.Error.to_string error))

(* piaf keeps a fiber on the switch while a response body is left unread
   (a run ended mid-stream, or a 401 whose body nobody reads), and
   [Piaf.Client.shutdown] does not end it, so a normal return would wait
   on that fiber forever. Raising the answer out of the switch cancels
   every fiber on it and closes the socket; lib/masc_http_client/pool.ml
   closes a client's scope the same way (Client_scope_closed). An
   exception that a fiber raises while it is cancelled comes out with the
   answer as Eio.Exn.Multiple and is not caught here: a teardown that
   fails is a bug to see. *)
let with_connection (type answer) env server ~timeout_s request (use : (_, Chat_operation.interruption) result -> answer)
    : answer =
  let exception Finished of answer in
  let clock = Eio.Stdenv.clock env in
  match
    Eio.Switch.run @@ fun sw ->
    let reached =
      Eio.Time.with_timeout clock timeout_s (fun () ->
          match Piaf.Client.create ~sw env server.base_uri with
          | Error error -> Ok (unreachable error)
          | Ok client -> Ok (request client))
    in
    match reached with
    | Error `Timeout -> raise (Finished (use (Error Chat_operation.Went_quiet)))
    | Ok reached -> raise (Finished (use reached))
  with
  | answer -> answer
  | exception Finished answer -> answer

let get env server ~timeout_s target =
  with_connection env server ~timeout_s
    (fun client ->
      match Piaf.Client.get client ~headers:(headers server ~accept:"application/json") target with
      | Error error -> unreachable error
      | Ok response -> (
        match Piaf.Body.to_string (Piaf.Response.body response) with
        | Error error -> unreachable error
        | Ok body -> Ok (Piaf.Status.to_code (Piaf.Response.status response), body)))
    Fun.id
