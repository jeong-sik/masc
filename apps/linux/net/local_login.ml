open Masc_desktop_chat

type failure =
  | Not_loopback
  | Key_missing of string
  | Key_unreadable of {
      path : string;
      why : string;
    }
  | Refused of {
      status : int;
      error : string option;
    }
  | No_session
  | Unreadable of string
  | No_answer of Chat_operation.interruption
  | Raised of string

let key_path ~workspace = List.fold_left Filename.concat workspace [ ".masc"; "auth"; "local-operator.key" ]
let local_login_path = [ "api"; "v1"; "auth"; "local-login" ]
let ok_status = 200

(* masc writes one 64-hex line; a file past this is not a key. *)
let key_max_bytes = 4096

let is_loopback uri =
  match Option.map (fun host -> String.lowercase_ascii (String.trim host)) (Uri.host uri) with
  | Some ("127.0.0.1" | "localhost" | "::1" | "[::1]") -> true
  | Some _ | None -> false

let first_nonblank_line text =
  List.find_map
    (fun line ->
      match String.trim line with
      | "" -> None
      | trimmed -> Some trimmed)
    (String.split_on_char '\n' text)

let key_file_problem (stats : Eio.File.Stat.t) =
  match stats.kind with
  | `Regular_file ->
    if not (Int64.equal stats.uid (Int64.of_int (Unix.geteuid ()))) then Some "another user owns the file"
    else if not (Int64.equal stats.nlink 1L) then Some "the file has more than one link"
    else if stats.perm land 0o077 <> 0 then Some "the key is accessible to other users"
    else None
  | `Symbolic_link -> Some "a link, not the file itself"
  | `Unknown | `Fifo | `Character_special | `Directory | `Block_device | `Socket -> Some "not a regular file"

(* The key signs anyone in as the local operator, so it is read by the
   TUI's rules (read_local_auth_file through
   Fs_compat.load_owned_regular_file_with_snapshot): the path itself is a
   private regular file of this user with one link, and the
   file opened is the file looked at. The look comes before the open:
   opening a FIFO would wait for a writer. The TUI also checks the folders
   above the file (ownership_root); this app does not. *)
let read_key env ~workspace =
  let path = key_path ~workspace in
  let unreadable why = Error (Key_unreadable { path; why }) in
  let file = Eio.Path.(Eio.Stdenv.fs env / path) in
  let read (named : Eio.File.Stat.t) =
    Eio.Path.with_open_in file (fun flow ->
        let opened = Eio.File.stat flow in
        if not (Int64.equal opened.dev named.dev && Int64.equal opened.ino named.ino) then
          Error "the file changed while it was opened"
        else
          match key_file_problem opened with
          | Some why -> Error why
          | None -> (
            match Eio.Buf_read.take_all (Eio.Buf_read.of_flow flow ~max_size:key_max_bytes) with
            | contents -> Ok contents
            | exception Eio.Buf_read.Buffer_limit_exceeded -> Error "the file is larger than a key"))
  in
  match Eio.Path.stat ~follow:false file with
  | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Error (Key_missing path)
  | exception (Eio.Io _ as error) -> unreadable (Printexc.to_string error)
  | named -> (
    match key_file_problem named with
    | Some why -> unreadable why
    | None -> (
      match read named with
      | exception (Eio.Io _ as error) -> unreadable (Printexc.to_string error)
      | Error why -> unreadable why
      | Ok contents -> (
        match first_nonblank_line contents with
        | Some key -> Ok key
        | None -> unreadable "the file is blank")))

(* The value of the first [__Host-masc_session] cookie in the Set-Cookie
   fields: what comes before the first ";" of a field is its name=value. *)
let session_cookie fields =
  List.find_map
    (fun field ->
      match String.split_on_char ';' field with
      | [] -> None
      | pair :: _attributes -> (
        match String.index_opt pair '=' with
        | None -> None
        | Some equals ->
          let name = String.trim (String.sub pair 0 equals) in
          let value = String.trim (String.sub pair (equals + 1) (String.length pair - equals - 1)) in
          if String.equal name Http_exchange.session_cookie_name && not (String.equal value "") then Some value
          else None))
    fields

let decoded reader body =
  match reader body with
  | value -> Ok value
  | exception (Atdgen_runtime.Oj_run.Error message | Yojson.Json_error message) -> Error message

let answered ~status ~cookies ~body =
  if status <> ok_status then
    (* The sentence only explains the status, so a body without one leaves
       the status to speak alone. *)
    let error =
      match decoded Sign_in_j.refusal_of_string body with
      | Ok (refusal : Sign_in_t.refusal) -> Some refusal.error
      | Error _ -> None
    in
    Error (Refused { status; error })
  else
    match (session_cookie cookies, decoded Sign_in_j.local_login_answer_of_string body) with
    | None, (Ok _ | Error _) -> Error No_session
    | Some _, Error message -> Error (Unreadable message)
    | Some cookie, Ok (answer : Sign_in_t.local_login_answer) ->
      Ok (Http_exchange.Session { cookie; csrf = answer.csrf_token })

let post env ~timeout_s base_uri key =
  let body = Sign_in_j.string_of_local_login_request { key } in
  let target = String.concat "/" (Http_exchange.base_path base_uri :: local_login_path) in
  let headers =
    Http_exchange.host_header base_uri
    @ Http_exchange.origin_header base_uri
    @ [ ("content-type", "application/json"); ("accept", "application/json") ]
  in
  Http_exchange.with_connection env base_uri ~timeout_s
    (fun client ->
      match Piaf.Client.post client ~headers ~body:(Piaf.Body.of_string body) target with
      | Error error -> Http_exchange.unreachable error
      | Ok response -> (
        match Piaf.Body.to_string (Piaf.Response.body response) with
        | Error error -> Http_exchange.unreachable error
        | Ok text ->
          Ok
            ( Piaf.Status.to_code (Piaf.Response.status response),
              Piaf.Headers.get_multi (Piaf.Response.headers response) "set-cookie",
              text )))
    (function
      | Error why -> Error (No_answer why)
      | Ok (status, cookies, body) -> answered ~status ~cookies ~body)

let sign_in env ~timeout_s base_uri ~workspace =
  if not (is_loopback base_uri) then Error Not_loopback
  else
    match read_key env ~workspace with
    | Error _ as failed -> failed
    | Ok key -> (
      match post env ~timeout_s base_uri key with
      | result -> result
      | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
      | exception error -> Error (Raised (Printexc.to_string error)))
