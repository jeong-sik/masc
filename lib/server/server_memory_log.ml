type keeper_turns =
  | Turn_ages of float list
  | Turns_unknown

let bytes_per_mib = 1024 * 1024
let bytes_per_word = Sys.word_size / 8
let mib_of_words words = string_of_int (words * bytes_per_word / bytes_per_mib)
let mib_of_bytes bytes = Int64.to_string (Int64.div bytes (Int64.of_int bytes_per_mib))

let line ~resident ~footprint ~(gc : Gc.stat) ~keeper_turns =
  let rss, rss_error =
    match resident with
    | Ok (sample : Process_memory.sample) ->
      mib_of_bytes sample.resident_bytes, ""
    | Error reason -> "unknown", Printf.sprintf " rss_error=%S" reason
  in
  let footprint_fields charged peak =
    Printf.sprintf " footprint_mib=%s footprint_peak_mib=%s" charged peak
  in
  let footprint, footprint_error =
    match footprint with
    | Ok (Some (counted : Process_memory.footprint)) ->
      footprint_fields (mib_of_bytes counted.charged_bytes) (mib_of_bytes counted.peak_bytes), ""
    | Ok None -> "", ""
    | Error reason ->
      footprint_fields "unknown" "unknown", Printf.sprintf " footprint_error=%S" reason
  in
  let turns, oldest =
    match keeper_turns with
    | Turns_unknown -> "unknown", "unknown"
    | Turn_ages [] -> "0", "none"
    | Turn_ages (first :: rest) ->
      ( string_of_int (1 + List.length rest)
      , Printf.sprintf "%.0f" (List.fold_left Float.max first rest) )
  in
  Printf.sprintf
    "process_memory: rss_mib=%s%s heap_mib=%s live_mib=%s top_heap_mib=%s \
     major_collections=%d compactions=%d keeper_turns=%s oldest_turn_s=%s%s%s"
    rss
    footprint
    (mib_of_words gc.heap_words)
    (mib_of_words gc.live_words)
    (mib_of_words gc.top_heap_words)
    gc.major_collections
    gc.compactions
    turns
    oldest
    rss_error
    footprint_error
;;

let keeper_turns ~base_path ~now =
  match Keeper_owner_registry.turns_in_flight ~base_path with
  | Some turns ->
    Turn_ages
      (List.map (fun (turn : Keeper_turn_slot.turn_in_flight) -> now -. turn.started_at) turns)
  | None -> Turns_unknown
;;

let sample_line ~clock ~base_path =
  (* [Process_memory.resident_set] is one Mach [task_info] trap on macOS and
     one [/proc/self/statm] read on Linux. [Process_memory.footprint] is one
     more trap on macOS and reads nothing on Linux. [Gc.quick_stat] does not
     walk the heap. The fiber calls all three directly. *)
  let resident = Process_memory.resident_set () in
  let footprint = Process_memory.footprint () in
  let gc = Gc.quick_stat () in
  (* NDT-OK: wall time only ages the running turns, whose start is wall time. *)
  let now = Eio.Time.now clock in
  line ~resident ~footprint ~gc ~keeper_turns:(keeper_turns ~base_path ~now)
;;

let run ~sw ~clock ~base_path ~interval_sec =
  Eio.Fiber.fork ~sw (fun () ->
    let rec loop () =
      Eio.Switch.run ~name:"process-memory-log" (fun _ ->
        match sample_line ~clock ~base_path with
        | text -> Log.Server.info "%s" text
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn ->
          (* A diagnostic line must not end the server: the switch this fiber
             runs on is the server's own. *)
          Log.Server.warn "process memory sample failed: %s" (Printexc.to_string exn));
      Eio.Time.sleep clock interval_sec;
      loop ()
    in
    loop ())
;;
