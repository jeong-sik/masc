(* A publisher can fail while another still has news. Never catch the
   station's cancellation or pass a remote response into the log. *)
let run fetch =
  match fetch () with
  | result -> result
  | exception ((Eio.Cancel.Cancelled _ | Sys.Break | Out_of_memory | Stack_overflow) as exn) ->
    Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
  | exception exn -> Error ("publisher failed (" ^ Printexc.exn_slot_name exn ^ ")")

let read ~fetch feed = run (fun () -> fetch feed)

let editions ~fetch feeds =
  let one (feed : Radio_reports.Feeds.t) = feed.id, read ~fetch feed in
  Eio.Fiber.List.map one feeds

type 'a replies = (string * ('a, string) result) list
type 'a collection = Complete of 'a replies | Deadline of 'a replies

module Mono = Eio.Time.Mono

let until mono seconds =
  let start = Mono.now mono in
  match Option.bind (Mtime.Span.of_float_ns (float_of_int seconds *. 1e9)) (Mtime.add_span start) with
  | Some deadline -> deadline
  | None -> invalid_arg "News deadline exceeds the monotonic clock range"

let submit ~sw ~mono ~deadline fetch =
  (* These requests belong to the caller's switch. The race below only
     waits on promises. Cancelling a waiter never joins a system resolver. *)
  let answer, publish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let value = run fetch in
    Eio.Promise.resolve publish (if Mtime.compare (Mono.now mono) deadline < 0 then Some value else None));
  answer

let article ~sw ~mono fetch =
  let deadline = until mono Radio_reports.Feeds.request_timeout_seconds in
  let answer = submit ~sw ~mono ~deadline fetch in
  Eio.Fiber.first (fun () -> Eio.Promise.await answer) (fun () -> Mono.sleep_until mono deadline; None)

let collect ~sw ~mono ~fetch feeds =
  let deadline = until mono Radio_reports.Feeds.edition_timeout_seconds in
  let request (feed : Radio_reports.Feeds.t) =
    feed.id, submit ~sw ~mono ~deadline (fun () -> fetch feed) in
  let pending = List.map request feeds in
  let wait () = List.iter (fun (_, answer) -> ignore (Eio.Promise.await answer)) pending in
  Eio.Fiber.first wait (fun () -> Mono.sleep_until mono deadline);
  let snapshot = List.map (fun (id, answer) -> id, Option.join (Eio.Promise.peek answer)) pending in
  let replies = List.map (fun (id, value) ->
    id, Option.value value ~default:(Error "Edition deadline reached")) snapshot in
  if List.for_all (fun (_, value) -> Option.is_some value) snapshot then Complete replies
  else Deadline replies
