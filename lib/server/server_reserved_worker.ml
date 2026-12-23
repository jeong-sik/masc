type names =
  { trace : string
  ; observer_failed : string
  ; retained : string
  }

type phase = Reserved | Started | Settled | Interrupted | Raised

let observe ~names ~subject ~base_path ~reserved_ns phase =
  let emit () =
    try Log.Server.routine_lazy (fun () ->
      let phase, identity = match phase with
        | Reserved -> "reserved", Printf.sprintf " base_path=%S" base_path
        | Started -> "started", "" | Settled -> "settled", ""
        | Interrupted -> "interrupted", "" | Raised -> "raised", "" in
      Printf.sprintf "%s %s reserved_ns=%Ld phase=%s at_ns=%Ld%s"
        names.trace subject reserved_ns phase (Mtime_clock.elapsed_ns ()) identity)
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | _ -> () in
  Eio.Cancel.protect emit

let start ~sw ~names ~subject ~base_path ~set_active ~work ~record ~observer =
  let reserved_ns = Mtime_clock.elapsed_ns () in
  let observe = observe ~names ~subject ~base_path ~reserved_ns in
  set_active true;
  let release () = set_active false in
  try
    observe Reserved;
    Eio.Switch.check sw;
    Eio.Fiber.fork ~sw (fun () ->
      Fun.protect ~finally:release (fun () ->
        try
          Eio.Fiber.yield ();
          observe Started;
          let settled = work () in
          observe Settled;
          record settled;
          (try observer settled with
           | Eio.Cancel.Cancelled _ as exn -> raise exn
           | exn -> Log.Server.warn "%s %s: %s"
               names.observer_failed subject (Printexc.to_string exn))
        with
        | Eio.Cancel.Cancelled _ as exn ->
            observe Interrupted;
            raise exn
        | exn ->
            observe Raised;
            Log.Server.warn "%s %s: %s" names.retained subject (Printexc.to_string exn)))
  with exn ->
    let bt = Printexc.get_raw_backtrace () in
    release ();
    Printexc.raise_with_backtrace exn bt
