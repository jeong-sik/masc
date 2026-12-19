type response = { status : int; body : string; mime : string }
type step = Respond of response | Read_event of int
type meth = Get | Post | Other

(* The largest event the page sends, with room to spare. *)
let max_event_bytes = 256

let policy =
  "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; \
   media-src 'self' blob:; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"

let pages = [ "/", ("index.html", "text/html"); "/camera.css", ("camera.css", "text/css");
              "/camera.js", ("camera.js", "text/javascript") ]

let json status value = { status; body = Yojson.Safe.to_string value; mime = "application/json" }
let empty status = json status (`Assoc [])

let headers response =
  [ "Content-Type", response.mime ^ "; charset=utf-8";
    "Content-Length", string_of_int (String.length response.body);
    "Content-Security-Policy", policy;
    "Permissions-Policy", "camera=(self), microphone=(), geolocation=()";
    "X-Content-Type-Options", "nosniff";
    "Cross-Origin-Resource-Policy", "same-origin";
    "Referrer-Policy", "no-referrer";
    "Cache-Control", "no-store";
    "Connection", "close" ]
  @ (if response.status = 405 then [ "Allow", "GET, POST" ] else [])

let values headers name =
  List.filter_map (fun (key, value) ->
    if String.equal (String.lowercase_ascii key) name then Some value else None) headers

let single headers name = match values headers name with [ value ] -> Some value | [] | _ :: _ -> None

let allowed ~port ~write ~target headers =
  let host = Printf.sprintf "127.0.0.1:%d" port in
  let hosted = values headers "host" = [ host ] in
  (* A clicked link can open the controls, never perform an action. *)
  let navigation =
    (not write) && String.equal target "/"
    && single headers "sec-fetch-mode" = Some "navigate"
    && single headers "sec-fetch-dest" = Some "document"
    && single headers "sec-fetch-user" = Some "?1" in
  if navigation then hosted
  else
    let origins = values headers "origin" in
    let same_origin = match origins with
      | [] -> not write
      | [ origin ] -> String.equal origin ("http://" ^ host)
      | _ :: _ :: _ -> false in
    let site = match values headers "sec-fetch-site" with
      | [] -> true
      | [ site ] -> String.equal site "none" || String.equal site "same-origin"
      | _ :: _ :: _ -> false in
    hosted && same_origin && site

(* The media type of a Content-Type value, without its parameters. *)
let media_type value =
  let main = match String.index_opt value ';' with Some at -> String.sub value 0 at | None -> value in
  String.lowercase_ascii (String.trim main)

let step preview ~port ~meth ~target ~headers =
  match meth with
  | Get ->
    if not (allowed ~port ~write:false ~target headers) then Respond (empty 403)
    else if String.equal target "/state" then
      Respond (json 200 (Camera_preview.snapshot_json (Camera_preview.snapshot preview)))
    else
      (match List.assoc_opt target pages with
       | None -> Respond (empty 404)
       | Some (file, mime) ->
         (match Camera_site.read file with
          | Some body -> Respond { status = 200; body; mime }
          | None -> Respond (empty 404)))
  | Post ->
    if not (allowed ~port ~write:true ~target headers) then Respond (empty 403)
    else if not (String.equal target "/event") then Respond (empty 404)
    else
      (match values headers "content-type", values headers "transfer-encoding",
             values headers "content-length" with
       | content_type :: _, [], [ length ] when String.equal (media_type content_type) "application/json" ->
         (match int_of_string_opt (String.trim length) with
          | Some bytes when bytes >= 1 && bytes <= max_event_bytes -> Read_event bytes
          | Some _ -> Respond (empty 413)
          | None -> Respond (empty 400))
       | _, _, _ -> Respond (empty 400))
  | Other -> Respond (empty 405)

let event preview body =
  if not (String.is_valid_utf_8 body) then empty 400
  else
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> empty 400
    | value ->
      (match Camera_preview.event_of_json value with
       | Error _ -> empty 400
       | Ok event ->
         (match Camera_preview.event preview event with
          | Ok answer -> json 200 answer
          | Error (Camera_preview.Conflict snapshot) -> json 409 (Camera_preview.snapshot_json snapshot)))

(* One request per connection, as the HTTP/1.0 server of the Python worker
   had it. A refused request's body is never read, and cohttp-eio reads the
   next request from the same connection while the client asks for
   keep-alive: the unread body would be answered as a request whose headers
   its sender chose. Ending the connection after the answer stops that. *)
exception Answered

let respond response writer =
  Cohttp_eio.Server.respond_string ~headers:(Http.Header.of_list (headers response))
    ~status:(Http.Status.of_int response.status) ~body:response.body () writer;
  raise Answered

let serve preview ~port socket =
  let callback _connection request body =
    let meth = match Http.Request.meth request with `GET -> Get | `POST -> Post | _ -> Other in
    let headers = Http.Header.to_list (Http.Request.headers request) in
    match step preview ~port ~meth ~target:(Http.Request.resource request) ~headers with
    | Respond response -> respond response
    | Read_event bytes ->
      (match Eio.Buf_read.(take bytes (of_flow ~max_size:bytes body)) with
       | text -> respond (event preview text)
       | exception (End_of_file | Eio.Buf_read.Buffer_limit_exceeded) -> respond (empty 400)) in
  Cohttp_eio.Server.run socket (Cohttp_eio.Server.make ~callback ())
    ~on_error:(function
      | Answered -> ()
      | exn -> Printf.eprintf "camera controls: %s\n%!" (Printexc.to_string exn))
