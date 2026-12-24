module Access = Page_access_laws
module Laws = Trpg_screen_laws
module Site = Trpg_table_worker_site
module Frames = Trpg_table_worker_frames

type answer = { status : int; mime : string; body : string }
type step = Answer of answer | Follow of int

let json status (value : Yojson.Safe.t) =
  Answer { status; mime = "application/json; charset=utf-8"; body = Yojson.Safe.to_string value }

let problem status why = json status (`Assoc [ "problem", `String why ])

(* -- Who asks. -- *)

let values headers name =
  List.filter_map (fun (key, value) ->
      if String.equal (String.lowercase_ascii key) name then Some value else None) headers

let answered ~port ~path headers =
  let given = values headers in
  let names = List.map (fun host -> Printf.sprintf "%s:%d" host port) [ "127.0.0.1"; "localhost" ] in
  Access.answered names Access.Look
    { path; host = given "host"; origin = given "origin"; site = given "sec-fetch-site"; mode = given "sec-fetch-mode";
      destination = given "sec-fetch-dest"; user = given "sec-fetch-user" }

(* -- What a query names. -- *)

(* More digits than any log has lines. *)
let most_digits = 9

(* A count has one text: a page named 01 is not the page of campaign 1. *)
let count text =
  let decimal = String.for_all (function '0' .. '9' -> true | _ -> false) text in
  let plain = String.equal text "0" || not (String.starts_with ~prefix:"0" text) in
  if text <> "" && decimal && plain && String.length text <= most_digits then int_of_string_opt text else None

(* The query as these names, each once, and no other. *)
let named query names =
  let same = List.equal String.equal (List.sort String.compare names) (List.sort String.compare (List.map fst query)) in
  let one name = match List.assoc_opt name query with
    | Some [ value ] -> Some (name, value)
    | Some ([] | _ :: _ :: _) | None -> None in
  let found = List.filter_map one names in
  if same && List.length found = List.length names then Some (fun name -> List.assoc name found) else None

type 'a asked = Asked of 'a | Not_so

let counts query required optional read =
  let given = List.filter (fun name -> List.mem_assoc name query) optional in
  match named query (required @ given) with
  | None -> Not_so
  | Some value ->
    let number name = count (value name) in
    if List.for_all (fun name -> Option.is_some (number name)) (required @ given) then
      read (fun name -> if List.mem name (required @ given) then number name else None)
    else Not_so

let within low high = function Some number -> low <= number && number <= high | None -> false
let from_one = function Some number -> number >= 1 | None -> true

let frames_asked query = counts query [ "after"; "limit" ] [ "campaign" ] (fun number ->
    match number "after", number "limit" with
    | Some after, Some most when within 1 Site.most_frames (Some most) && from_one (number "campaign") ->
      Asked (after, most, number "campaign")
    | (Some _ | None), (Some _ | None) -> Not_so)

let campaigns_asked query = counts query [ "limit" ] [ "before" ] (fun number ->
    match number "limit" with
    | Some most when within 1 Site.most_frames (Some most) && from_one (number "before") -> Asked (most, number "before")
    | Some _ | None -> Not_so)

let picture_asked query = match named query [ "edition"; "round" ] with
  | None -> Not_so
  | Some value ->
    (match count (value "round") with
     | Some round when round >= 1 -> Asked (value "edition", round)
     | Some _ | None -> Not_so)

(* The browser names the last frame that it had when it connects again. *)
let follow_asked query headers = counts query [ "after" ] [] (fun number ->
    match number "after", values headers "last-event-id" with
    | Some after, [] -> Asked after
    | Some after, [ last ] -> (match count last with Some last -> Asked (max after last) | None -> Not_so)
    | Some _, _ :: _ :: _ | None, ([] | _ :: _) -> Not_so)

(* -- What is answered. -- *)

let unserved = function
  | Frames.Unreadable why -> problem 500 why
  | Frames.No_campaign number -> problem 404 (Printf.sprintf "no campaign %d ended before the last one opened" number)

let frames_page (page : Frames.page) =
  json 200 (`Assoc [ "edition", `String page.edition; "total", `Int page.total; "frames", `List page.shown;
                     "unopened", `List (Trpg_table.Screen.lines None) ])

(* What a page that holds an edition no longer served takes to load itself
   again. *)
let edition_gone = 409

let picture round = function
  | Frames.Drawing -> json 200 (`Assoc [ "kind", `String "drawing" ])
  | Frames.Drawn (`Assoc shapes) -> json 200 (`Assoc (("kind", `String "drawn") :: shapes))
  | Frames.Drawn (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) ->
    problem 500 "the picture is not an object"
  | Frames.Refused why -> json 200 (`Assoc [ "kind", `String "refused"; "reason", `String why ])
  | Frames.Not_asked -> problem 404 (Printf.sprintf "no picture of round %d was asked" round)
  | Frames.No_edition -> problem edition_gone "the screen serves no such edition"

let answer_with served = function Ok value -> served value | Error why -> unserved why

let file (site : Site.t) path = match List.assoc_opt path site.files with
  | Some (mime, body) -> Answer { status = 200; mime; body }
  | None -> problem 404 "no such page"

let read (site : Site.t) frames path query headers = match path, query with
  (* The page of a campaign that ended is the same page, told which to read. *)
  | "/", _ :: _ -> counts query [ "campaign" ] [] (fun number -> if from_one (number "campaign") then Asked () else Not_so)
                   |> (function Asked () -> file site "/" | Not_so -> problem 400 "campaign is a number from 1")
  | "/api/layout", [] -> json 200 site.layout
  | "/api/campaigns", query ->
    (match campaigns_asked query with
     | Asked (most, before) -> answer_with (json 200) (Frames.listing frames ~before ~most)
     | Not_so ->
       problem 400 (Printf.sprintf "before is a campaign's number, and limit is 1 to %d" Site.most_frames))
  | "/api/frames", query ->
    (match frames_asked query with
     | Asked (after, most, campaign) -> answer_with frames_page (Frames.page frames ~campaign ~after ~most)
     | Not_so ->
       problem 400 (Printf.sprintf "after is a count, limit is 1 to %d, and a campaign is a number from 1"
                      Site.most_frames))
  | "/api/pictures", query ->
    (match picture_asked query with
     | Asked (edition, round) -> answer_with (picture round) (Frames.picture frames ~edition ~round)
     | Not_so -> problem 400 "edition is the one the frames came in, and round a number from 1")
  | "/api/live", query ->
    (match follow_asked query headers with
     | Asked after -> Follow after
     | Not_so -> problem 400 "after is a count")
  | path, [] -> file site path
  | _, _ :: _ -> problem 404 "no such page"

let step site frames ~port ~reads ~target headers =
  let asked = Uri.of_string target in
  let path = Uri.path asked in
  if not (answered ~port ~path headers) then problem 403 "not from this screen"
  else if not reads then problem 405 "the screen only reads"
  else read site frames path (Uri.query asked) headers

(* -- The stream. -- *)

let event ?seq name (value : Yojson.Safe.t) =
  Printf.sprintf "%sevent: %s\ndata: %s\n\n" (Option.fold ~none:"" ~some:(Printf.sprintf "id: %d\n") seq) name
    (Yojson.Safe.to_string value)

let written (site : Site.t) frames = function
  | Laws.Problem why -> [ event "problem" (`Assoc [ "problem", `String why ]) ]
  | Laws.Table (edition, total, listed) ->
    [ event "table" (`Assoc [ "edition", `String edition; "total", `Int total; "page", `String site.name;
                              "listed", `Int listed ]) ]
  | Laws.List_changed listed -> [ event "list" (`Assoc [ "listed", `Int listed ]) ]
  | Laws.Frames (first, last) ->
    (* Of the very lines that [served] counted: nothing runs in between, and
       they were folded once when they were read, so no frame is missing. *)
    (match Frames.page frames ~campaign:None ~after:(first - 1) ~most:(last - first + 1) with
     | Ok page -> List.mapi (fun at frame -> event ~seq:(first + at) "frame" frame) page.shown
     | Error (Frames.Unreadable _ | Frames.No_campaign _) -> [])

(* Seconds between the comments that keep a quiet stream open. *)
let keep_open = 15.0

let stream site frames ~clock ~after out =
  let send texts =
    List.iter (Eio.Buf_write.string out) texts;
    Eio.Buf_write.flush out in
  let rec go page =
    let served = Frames.served frames in
    let page, messages = Laws.follow String.equal String.equal Site.most_frames page served in
    (* All are written out before the first is sent: while one is sent, the
       table may change. *)
    send (List.concat_map (written site frames) messages);
    let rec quiet () =
      match Eio.Time.with_timeout clock keep_open (fun () -> Frames.await_change frames served; Ok ()) with
      | Ok () -> ()
      | Error `Timeout -> send [ ": the table is quiet\n\n" ]; quiet () in
    quiet ();
    go page in
  go (Laws.opened after)

(* -- The server. -- *)

let policy = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; \
              base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

let headers mime = Http.Header.of_list [
    "Content-Type", mime; "Content-Security-Policy", policy; "X-Content-Type-Options", "nosniff";
    "Cross-Origin-Resource-Policy", "same-origin"; "Referrer-Policy", "no-referrer"; "Cache-Control", "no-store";
    "Connection", "close" ]

(* One request per connection: the body of a refused request is never read,
   and cohttp-eio would answer it as the next request. *)
exception Answered

let serve site frames ~clock ~port socket =
  let callback _connection request _body =
    let reads = match Http.Request.meth request with `GET -> true | _ -> false in
    match step site frames ~port ~reads ~target:(Http.Request.resource request)
            (Http.Header.to_list (Http.Request.headers request)) with
    | Answer { status; mime; body } ->
      `Response (fun writer ->
          Cohttp_eio.Server.respond_string ~headers:(headers mime) ~status:(Http.Status.of_int status) ~body () writer;
          raise Answered)
    | Follow after ->
      `Expert (Http.Response.make ~headers:(headers "text/event-stream; charset=utf-8") (),
               fun _in out -> stream site frames ~clock ~after out) in
  Cohttp_eio.Server.run socket (Cohttp_eio.Server.make_response_action ~callback ())
    ~on_error:(function
      (* A closed tab or a lost connection ends its request here. *)
      | Answered | Eio.Io (Eio.Net.E _, _) -> ()
      | problem -> Printf.eprintf "trpg-table screen: %s\n%!" (Printexc.to_string problem))
