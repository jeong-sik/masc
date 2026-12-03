(* Hands [-count] frames from an Eio worker domain to the GTK main loop
   through Mailbox, as the app does, at [-rate] a second (0: as fast as it
   can). The worker decodes each frame, as the app does, and before every
   [-collect-every]th frame runs a minor collection, which needs the main
   domain to stop with it. Left to the allocation alone, when the first
   collection comes depends on the Eio backend and the minor heap size, so
   the control could end before one came and pass for the wrong reason.

   -loop gmain runs GMain.main, which releases the runtime lock around
   poll() (Glib.Main.wrap_poll_func). -loop raw is the negative control: a
   hand-written Glib.Main.iteration loop that never calls wrap_poll_func,
   so the main domain keeps its lock in poll() and the worker's collection
   waits on it (D6 rule 1). No timer wakes the loop but one watchdog, which
   fires once after [-watchdog] seconds.

   Exit 0: every frame came once and in order. 3: the watchdog fired.
   1: a frame came out of order, twice or not decoded. *)

open Masc_desktop_session

let frame_json seq =
  Printf.sprintf
    {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":%d,"messageId":"m","delta":"frame %d","metadata":{"masc":{"threadId":"keeper:check","runId":"r","textResponse":{"content_generation":1,"stream_scope":1}}}}|}
    seq seq

type item =
  | Frame of { seq : int; pushed_at : float }
  | Worker_failed of string

let count = ref 1000
let rate = ref 50
let watchdog_s = ref 60
let collect_every = ref 100
let raw = ref false

let () =
  Arg.parse
    [
      ("-count", Arg.Set_int count, " frames to hand over");
      ("-rate", Arg.Set_int rate, " frames a second, 0 for as fast as it can");
      ("-watchdog", Arg.Set_int watchdog_s, " seconds before giving up");
      ("-collect-every", Arg.Set_int collect_every, " frames between minor collections, 0 for none");
      ("-loop", Arg.Symbol ([ "gmain"; "raw" ], fun name -> raw := name = "raw"), " main loop");
    ]
    (fun _ -> ())
    "bridge_check [-count N] [-rate N] [-watchdog S] [-collect-every N] [-loop gmain|raw]"

let worker mailbox () =
  Eio_posix.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let started = Eio.Time.now clock in
  let rec push seq =
    if seq <= !count then begin
      (if !rate > 0 then
         let due = started +. (float_of_int (seq - 1) /. float_of_int !rate) in
         Eio.Time.sleep_until clock due);
      (* Right after the sleep the main domain waits in poll() for this
         frame, so the collection meets it there. *)
      if !collect_every > 0 && seq mod !collect_every = 0 then Gc.minor ();
      match Masc_desktop_chat.Keeper_chat_wire_j.frame_of_string (frame_json seq) with
      | (_ : Masc_desktop_chat.Keeper_chat_wire_t.frame) ->
        Mailbox.push mailbox (Frame { seq; pushed_at = Unix.gettimeofday () });
        push (seq + 1)
      | exception Atdgen_runtime.Oj_run.Error message -> Mailbox.push mailbox (Worker_failed message)
    end
  in
  push 1

type outcome =
  | Running
  | All_came
  | Broken of string
  | Watchdog

let () =
  ignore (GMain.init ());
  let mailbox = Mailbox.create () in
  let outcome = ref Running in
  let expected = ref 1 in
  let latencies = ref [] in
  let loop = Glib.Main.create true in
  let finish result =
    if !outcome = Running then begin
      outcome := result;
      if !raw then Glib.Main.quit loop else GMain.quit ()
    end
  in
  let take item =
    match (!outcome, item) with
    | Running, Frame { seq; pushed_at } when seq = !expected ->
      latencies := (Unix.gettimeofday () -. pushed_at) :: !latencies;
      incr expected;
      if seq = !count then finish All_came
    | Running, Frame { seq; pushed_at = _ } -> finish (Broken (Printf.sprintf "frame %d came, %d was next" seq !expected))
    | Running, Worker_failed message -> finish (Broken message)
    | (All_came | Broken _ | Watchdog), (Frame _ | Worker_failed _) -> ()
  in
  ignore
    (GMain.Io.add_watch ~cond:[ `IN ]
       ~callback:(fun _ ->
         List.iter take (Mailbox.take_all mailbox);
         true)
       (GMain.Io.channel_of_descr (Mailbox.wake_fd mailbox)));
  ignore
    (GMain.Timeout.add ~ms:(!watchdog_s * 1000) ~callback:(fun () ->
         finish Watchdog;
         false));
  let started = Unix.gettimeofday () in
  let domain = Domain.spawn (worker mailbox) in
  if !raw then
    while Glib.Main.is_running loop do
      ignore (Glib.Main.iteration true)
    done
  else GMain.main ();
  let seconds = Unix.gettimeofday () -. started in
  let sorted = List.sort Float.compare !latencies |> Array.of_list in
  let percentile p =
    match Array.length sorted with
    | 0 -> nan
    | n -> sorted.(min (n - 1) (int_of_float (p *. float_of_int n))) *. 1000.
  in
  Printf.printf "loop=%s count=%d rate=%d delivered=%d seconds=%.1f p50_ms=%.2f p99_ms=%.2f outcome=%s\n%!"
    (if !raw then "raw" else "gmain")
    !count !rate (!expected - 1) seconds (percentile 0.5) (percentile 0.99)
    (match !outcome with
     | All_came -> "all"
     | Broken message -> "broken: " ^ message
     | Watchdog -> "watchdog"
     | Running -> "running");
  match !outcome with
  | All_came ->
    Domain.join domain;
    exit 0
  | Watchdog | Running -> exit 3 (* The worker may still wait on the stopped main domain. *)
  | Broken _ -> exit 1
