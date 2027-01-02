(* Only --fetch opens a connection. The source is fixed by the published
   bulletin configuration. A supplied observation never selects an address. *)
module Bulletin = Radio_outside.Bulletin

let send env result =
  (* Network or JSON errors may quote input. Only fixed diagnostics leave
     the companion, including when someone replays a saved response. *)
  let answer = match result with
    | Ok edition -> `Assoc [ "ok", edition ]
    | Error problem -> `Assoc [ "refused", `String (Bulletin.reason problem) ] in
  Eio.Flow.copy_string (Yojson.Safe.to_string answer ^ "\n") (Eio.Stdenv.stdout env)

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
  let ask = Radio_outside.Web.send clock in
  let answer = Eio.Switch.run (fun sw ->
    Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
      Bulletin.fetch source ask ~now)) in
  send env answer;
  0
