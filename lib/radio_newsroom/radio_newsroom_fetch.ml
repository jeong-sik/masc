(* A publisher can fail while another still has news. Never catch the
   station's cancellation or pass a remote response into the log. *)
let run fetch =
  match fetch () with
  | result -> result
  | exception ((Eio.Cancel.Cancelled _ | Sys.Break | Out_of_memory | Stack_overflow) as exn) ->
    Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
  | exception exn -> Error ("publisher failed (" ^ Printexc.exn_slot_name exn ^ ")")

let editions ~fetch feeds =
  let one (feed : Radio_reports.Feeds.t) =
    feed.id, run (fun () -> fetch feed) in
  Eio.Fiber.List.map one feeds
