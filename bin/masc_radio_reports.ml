(* Only --fetch and --preview open connections. The published catalogue
   defines which addresses are allowed. Observations are always offline. *)
module Bulletin = Radio_outside.Bulletin

let write env response =
  Eio.Flow.copy_string (Yojson.Safe.to_string response ^ "\n") (Eio.Stdenv.stdout env)

let connected env read =
  let ask = Radio_outside.Web.send (Eio.Stdenv.clock env) in
  Eio.Switch.run (fun sw ->
    Masc_http_client.with_scoped_pool ~sw ~env (fun () -> read sw ask))

let send env result =
  (* Network or JSON errors may quote input. Only fixed diagnostics leave
     the companion, including when someone replays a saved response. *)
  let answer = match result with
    | Ok edition -> `Assoc [ "ok", edition ]
    | Error problem -> `Assoc [ "refused", `String (Bulletin.reason problem) ] in
  write env answer

let supplied source env =
  (* Every byte of a JSON string could be escaped as \u00HH. Also allow
     the array, receipt time, Date and Age headers and newline. *)
  let kib = match source with Bulletin.Weather -> Radio_reports.Weather.most_kib | Traffic -> Radio_reports.Traffic.most_kib in
  let max_size = 6 * kib * 1024 + 1024 in
  let input = Eio.Buf_read.of_flow ~max_size (Eio.Stdenv.stdin env) in
  let rec next () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
    | line -> send env (Bulletin.read source line); next () in
  next ()

let fetch source env =
  let clock = Eio.Stdenv.clock env in
  let now () = Eio.Time.now clock in
  let answer = connected env (fun _ ask -> Bulletin.fetch source ask ~now) in
  send env answer;
  0

module News = struct
  (* One process and one connection pool per edition. The station supplies
     only catalogue IDs. An observation on stdin cannot initiate a request. *)
  module Articles = Radio_reports.Articles
  module Feeds = Radio_reports.Feeds
  module Fetch = Radio_newsroom.Fetch
  module Json = Addon_records.Json

  let text value = `String value

  let article (entry : Articles.t) : Yojson.Safe.t =
    `Assoc [
      "url", text entry.address; "title", text entry.headline;
      "published_at", `Float entry.published_at; "expires_at", `Float entry.expires_at;
    ]

  let send env results =
    (* An empty feed is available. A failed publication must not withdraw
       an older edition as though the publisher had confirmed its removal. *)
    let edition = function
      | id, Error _ -> id, `Null
      | id, Ok entries -> id, `List (List.map article entries) in
    write env (`Assoc [ "ok", `Assoc (List.map edition results) ]);
    0

  let invalid env =
    write env (`Assoc [ "refused", text "invalid_frame" ]);
    0

  let fetch ids env =
    let feeds =
      if ids = [] || Option.is_some (Json.repeated ids) then Error ()
      else Masc_result_list.map (fun id -> Option.to_result (Feeds.find id) ~none:()) ids in
    match feeds with
    | Error () -> invalid env
    | Ok feeds ->
      connected env (fun sw ask ->
        let mono = Eio.Stdenv.mono_clock env in
        match Fetch.collect ~sw ~mono ~fetch:(Radio_outside.Pages.articles ask) feeds with
        | Complete replies -> send env replies
        | Deadline replies ->
          (* This single-use reader owns no station files. Write the whole
             reply to the OS pipe before terminating. Unwinding the switch
             here could wait on getaddrinfo past the host's deadline. *)
          Unix._exit (send env replies))

  let observe id env =
    match Feeds.find id with
    | None -> invalid env
    | Some feed ->
      let input = Eio.Buf_read.of_flow ~max_size:(Articles.longest_answer + 1) (Eio.Stdenv.stdin env) in
      let read () =
        match Eio.Buf_read.take_all input with
        | exception Eio.Buf_read.Buffer_limit_exceeded -> Error "feed too large"
        | bytes -> Articles.read feed bytes in
      send env [ id, Fetch.run read ]

  let publication : Articles.publication -> Yojson.Safe.t = function
    | Published stamp -> `List [ text "published"; text stamp ]
    | Missing -> `List [ text "missing" ]
    | Invalid -> `List [ text "invalid" ]
    | Ambiguous -> `List [ text "ambiguous" ]

  let unavailable = `Assoc [ "refused", text "article_unavailable" ]

  (* The first line contains the exact address and title selected by the
     desk. A stored observation supplies the original bytes after that line.
     No arbitrary URL or response body can become a new fetch request. *)
  let article_request id env read =
    let input = Eio.Buf_read.of_flow ~max_size:(Articles.longest_answer + 1) (Eio.Stdenv.stdin env) in
    let frame =
      match Eio.Buf_read.line input with
      | line -> Json.of_string line
      | exception (End_of_file | Eio.Buf_read.Buffer_limit_exceeded) -> Error "Missing article" in
    match Feeds.find id, frame with
    | Some feed, Ok (`List [ `String address; `String headline ])
      when Feeds.is_article feed.publisher address &&
           Result.is_ok (Radio_station.Text.plain ~most:Articles.longest_headline headline) ->
      let response = match Fetch.run (fun () -> read input feed.publisher ~address ~headline) with
        | Ok (page : Articles.preview) ->
          `Assoc [ "ok", `Assoc [ "summary", text page.summary; "published", publication page.published ] ]
        | Error _ -> unavailable in
      write env response;
      0
    | Some _, (Ok _ | Error _) | None, _ -> invalid env

  let observe_article id env =
    article_request id env (fun input publisher ~address ~headline ->
      match Eio.Buf_read.take_all input with
      | exception Eio.Buf_read.Buffer_limit_exceeded -> Error "Page too large"
      | page -> Articles.preview publisher ~address ~headline page)

  let preview id env =
    article_request id env (fun input publisher ~address ~headline ->
      if not (Eio.Buf_read.at_end_of_input input) then Error "Unexpected observation"
      else connected env (fun sw ask ->
        let mono = Eio.Stdenv.mono_clock env in
        match Fetch.article ~sw ~mono (fun () -> Radio_outside.Pages.preview ask publisher ~address ~headline) with
        | Some response -> response
        | None ->
          (* As with the edition reader, DNS may still hold the switch. *)
          write env unavailable;
          Unix._exit 0))
end
