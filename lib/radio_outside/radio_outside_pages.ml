module Articles = Radio_reports.Articles
module Feeds = Radio_reports.Feeds
module Traffic = Radio_reports.Traffic
module Weather = Radio_reports.Weather
module Web = Radio_outside_web

open Result.Syntax

type failure = Unanswered of string | Status of int

let page ?(headers = []) (send : Web.send) ~seconds ~most url =
  let* reply = send ~seconds ~most { url; headers; form = None }
    |> Result.map_error (fun why -> Unanswered why) in
  if reply.status = 200 then Ok reply else Error (Status reply.status)

let weather send ~now =
  let* reply =
    page send ~seconds:15. ~most:(Weather.most_kib * 1024) Weather.source
    |> Result.map_error (function Unanswered _ -> Weather.Source | Status _ -> Weather.Status) in
  Weather.observe reply.body ~now:(now ())

(* The traffic centre has a web page for its errors. *)
let is_json reply = match Option.map (String.split_on_char ';') (Web.header "Content-Type" reply) with
  | Some (kind :: _) -> String.lowercase_ascii (String.trim kind) = "application/json"
  | Some [] | None -> false

let traffic send ~now =
  let headers = [ "Cache-Control", "no-cache" ] in
  let* reply = page send ~headers ~seconds:10. ~most:(Traffic.most_kib * 1024) Traffic.source
    |> Result.map_error (function Unanswered _ -> Traffic.Source | Status _ -> Traffic.Status) in
  if is_json reply then
    Traffic.observe reply.body
      ~date:(Option.value (Web.header "Date" reply) ~default:"")
      ~age:(Option.value (Web.header "Age" reply) ~default:"0")
      ~now:(now ())
  else Error Traffic.Content_type

let of_publisher send url =
  page send ~seconds:(Float.of_int Feeds.request_timeout_seconds)
    ~most:Articles.longest_answer url |> Result.map_error (function
    | Unanswered why -> "the publisher did not answer: " ^ why
    | Status status -> Printf.sprintf "the publisher answered with status %d" status)

let articles send (feed : Feeds.t) =
  let* reply = of_publisher send feed.address in
  Articles.read feed reply.body

let preview send publisher ~address ~headline =
  if Feeds.is_article publisher address then
    let* reply = of_publisher send address in
    Articles.preview publisher ~address ~headline reply.body
  else Error "this is not the address of an article"

let summary send publisher ~address ~headline =
  let+ page = preview send publisher ~address ~headline in
  page.summary
