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

let write env response =
  Eio.Flow.copy_string (Yojson.Safe.to_string response ^ "\n") (Eio.Stdenv.stdout env);
  0

let send env results =
  (* An empty feed is available. A failed publication must not withdraw
     an older edition as though the publisher had confirmed its removal. *)
  let edition = function
    | id, Error _ -> id, `Null
    | id, Ok entries -> id, `List (List.map article entries) in
  write env (`Assoc [ "ok", `Assoc (List.map edition results) ])

let invalid env = write env (`Assoc [ "refused", text "invalid_frame" ])

let fetch ids env =
  let feeds =
    if ids = [] || Option.is_some (Json.repeated ids) then Error ()
    else Masc_result_list.map (fun id -> Option.to_result (Feeds.find id) ~none:()) ids in
  match feeds with
  | Error () -> invalid env
  | Ok feeds ->
    let ask = Radio_outside.Web.send (Eio.Stdenv.clock env) in
    let fetch = Radio_outside.Pages.articles ask in
    let editions = Eio.Switch.run (fun sw ->
      Masc_http_client.with_scoped_pool ~sw ~env (fun () -> Fetch.editions ~fetch feeds)) in
    send env editions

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
