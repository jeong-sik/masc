module Articles = Radio_reports.Articles
module Feeds = Radio_reports.Feeds
module Traffic = Radio_reports.Traffic
module Weather = Radio_reports.Weather
module Web = Radio_outside_web

open Result.Syntax

let page ?(headers = []) (send : Web.send) who ~seconds ~kib url =
  let unanswered why = who ^ " did not answer: " ^ why in
  let* reply = Result.map_error unanswered (send ~seconds ~most:(kib * 1024) { url; headers; form = None }) in
  if reply.status = 200 then Ok reply else Error (Printf.sprintf "%s answered with status %d" who reply.status)

let weather send ~now =
  let* reply =
    page send "the weather service" ~seconds:15. ~kib:Weather.most_kib Weather.source
    |> Result.map_error (fun _ -> Weather.Source) in
  Weather.observe reply.body ~now:(now ())

(* The traffic centre has a web page for its errors. *)
let is_json reply = match Option.map (String.split_on_char ';') (Web.header "Content-Type" reply) with
  | Some (kind :: _) -> String.lowercase_ascii (String.trim kind) = "application/json"
  | Some [] | None -> false

let traffic send ~now =
  let headers = [ "Cache-Control", "no-cache" ] in
  let* reply = page send ~headers "the traffic centre" ~seconds:10. ~kib:Traffic.most_kib Traffic.source in
  if is_json reply then
    Traffic.parse reply.body
      ~date:(Option.value (Web.header "Date" reply) ~default:"")
      ~age:(Option.value (Web.header "Age" reply) ~default:"0")
      ~now:(now ())
  else Error "the traffic centre answered with something else than JSON"

let of_publisher send url = page send "the publisher" ~seconds:10. ~kib:2048 url

let articles send (feed : Feeds.t) =
  let* reply = of_publisher send feed.address in
  Articles.read feed reply.body

let summary send publisher ~address ~headline =
  if Feeds.is_article publisher address then
    let* reply = of_publisher send address in
    Articles.summary publisher ~address ~headline reply.body
  else Error "this is not the address of an article"
