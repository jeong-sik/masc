open Agent_core_test_deps
open Llm_provider
open Http_stream_reader

let rules =
  [ (* ── read_ndjson idle_timeout tests ──────────────────── *)
    holds "read_ndjson: no clock/idle_timeout preserves default behaviour" (fun () ->
      Eio_main.run (fun _env ->
        let flow = Eio.Flow.string_source "{\"a\":1}\n{\"b\":2}\n" in
        let reader = Eio.Buf_read.of_flow ~max_size:1024 flow in
        let lines = ref [] in
        read_ndjson ~reader ~on_line:(fun l ->
          lines := l :: !lines;
          Continue Output) ();
        List.rev !lines = [ "{\"a\":1}"; "{\"b\":2}" ]))
  ; holds "read_ndjson: idle_timeout fires when stream stalls mid-read" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      (* Push one line and keep the sink open (never closed, never written
         again) — the second [Eio.Buf_read.line] call will hang. *)
      Eio.Flow.copy_string "{\"a\":1}\n" sink;
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      try
        read_ndjson ~clock ~idle_timeout:0.05 ~reader ~on_line:(fun _ -> Continue Output) ();
        false
      with
      | Eio.Time.Timeout -> true)
  (* ── read_sse idle_timeout tests ──────────────────────── *)
  ; holds "read_sse: no clock/idle_timeout preserves default behaviour" (fun () ->
      Eio_main.run (fun _env ->
        let flow = Eio.Flow.string_source "data: hello\n\ndata: world\n\n" in
        let reader = Eio.Buf_read.of_flow ~max_size:1024 flow in
        let payloads = ref [] in
        read_sse ~reader ~on_data:(fun ~event_type:_ d ->
          payloads := d :: !payloads;
          Continue Output) ();
        List.rev !payloads = [ "hello"; "world" ]))
  ; holds "read_sse: on_bodiless_body fires for a body with no data payload" (fun () ->
      Eio_main.run (fun _env ->
        let body = {|{"error":{"code":429,"message":"slow down"}}|} in
        let flow = Eio.Flow.string_source (body ^ "\n") in
        let reader = Eio.Buf_read.of_flow ~max_size:1024 flow in
        let data_calls = ref 0 in
        let bodiless = ref None in
        read_sse
          ~reader
          ~on_data:(fun ~event_type:_ _ ->
            incr data_calls;
            Continue Output)
          ~on_bodiless_body:(fun raw -> bodiless := Some raw)
          ();
        !data_calls = 0 && !bodiless = Some (body ^ "\n")))
  ; holds "read_sse: on_bodiless_body stays silent once data is dispatched" (fun () ->
      Eio_main.run (fun _env ->
        let flow = Eio.Flow.string_source "data: hello\n\n" in
        let reader = Eio.Buf_read.of_flow ~max_size:1024 flow in
        let data_calls = ref 0 in
        let bodiless_calls = ref 0 in
        read_sse
          ~reader
          ~on_data:(fun ~event_type:_ _ ->
            incr data_calls;
            Continue Output)
          ~on_bodiless_body:(fun _ -> incr bodiless_calls)
          ();
        !data_calls = 1 && !bodiless_calls = 0))
  ; holds "read_sse: on_bodiless_body never sees a truncated body" (fun () ->
      Eio_main.run (fun _env ->
        let flow = Eio.Flow.string_source {|{"error":{"code":429,"message":"slow down"}}|} in
        let reader = Eio.Buf_read.of_flow ~max_size:1024 flow in
        let bodiless_calls = ref 0 in
        read_sse
          ~reader
          ~max_bodiless_body_bytes:16
          ~on_data:(fun ~event_type:_ _ -> Continue Output)
          ~on_bodiless_body:(fun _ -> incr bodiless_calls)
          ();
        !bodiless_calls = 0))
  ; holds "read_sse: idle_timeout fires when stream stalls mid-read" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      Eio.Flow.copy_string "data: hello\n" sink;
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      try
        read_sse ~clock ~idle_timeout:0.05 ~reader ~on_data:(fun ~event_type:_ _ -> Continue Output) ();
        false
      with
      | Eio.Time.Timeout -> true)
  (* ── Agent Core contract: first_event_timeout (TTFT/prefill) tests ── *)

  (* Acceptance (a): a silent prefill that produces its first event AFTER the
     short inter-token idle but WITHIN the first-event budget must succeed —
     NOT be cancelled as a first-token timeout. Reverting the change (using the
     short idle for the first event) makes this test fail: the 0.2s silent
     prefill exceeds the 0.05s idle. *)
  ; holds "read_sse: first_event_timeout admits a silent prefill past idle" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      let payloads = ref [] in
      Eio.Fiber.both
        (fun () ->
           (* Silent for 0.2s: longer than idle (0.05), shorter than the
              first-event budget (1.0). Then emit the first event and close. *)
           Eio.Time.sleep clock 0.2;
           Eio.Flow.copy_string "data: hello\n\n" sink;
           Eio.Flow.close sink)
        (fun () ->
           read_sse
             ~clock
             ~idle_timeout:0.05
             ~first_event_timeout:1.0
             ~reader
             ~on_data:(fun ~event_type:_ d ->
          payloads := d :: !payloads;
          Continue Output)
             ());
      List.rev !payloads = [ "hello" ])
  (* Acceptance (b): no first event ever arrives — the short first-event budget
     still guards a dead connect even though the inter-token idle budget is
     long. *)
  ; holds "read_sse: first_event_timeout fires when no first event arrives" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, _sink = Eio_unix.pipe sw in
      (* Keep the sink open and never write: the first line read hangs. The long
         idle budget (1.0) must NOT rescue it; the first-event budget (0.05) does
         the guarding. *)
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      try
        read_sse
          ~clock
          ~idle_timeout:1.0
          ~first_event_timeout:0.05
          ~reader
          ~on_data:(fun ~event_type:_ _ -> Continue Output)
          ();
        false
      with
      | Eio.Time.Timeout -> true)
  (* Acceptance (c): after the first event, inter-token idle still guards a
     stalled active stream — unchanged behaviour. The first-event budget (1.0)
     is long; the idle budget (0.05) is what fires once the stream has
     produced. *)
  ; holds "read_sse: idle_timeout still guards after the first event" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      (* The first output event arrives immediately and is dispatched, then the
         stream goes silent. *)
      Eio.Flow.copy_string "data: hello\n\n" sink;
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      try
        read_sse
          ~clock
          ~idle_timeout:0.05
          ~first_event_timeout:1.0
          ~reader
          ~on_data:(fun ~event_type:_ _ -> Continue Output)
          ();
        false
      with
      | Eio.Time.Timeout -> true)
  (* The consumer, not the transport, says when the stream has produced. A
     Responses stream opens with [response.created] and an Anthropic stream with
     [message_start] before prefill; a reader that switched budgets on that
     first data line put the silent prefill under the short inter-token idle
     (gpt-5.6-luna, 2026-09-10, 164 s: "stream_idle_timeout_s deadline exceeded
     while awaiting_first_delta"). Here the first event is reported as
     [Prelude], the stream is then silent for 0.2 s (> idle 0.05, < first-event
     1.0), and the output event that follows must still be delivered. *)
  ; holds "read_sse: a prelude event does not end the first-event wait" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      let payloads = ref [] in
      Eio.Fiber.both
        (fun () ->
           Eio.Flow.copy_string "data: created\n\n" sink;
           Eio.Time.sleep clock 0.2;
           Eio.Flow.copy_string "data: hello\n\n" sink;
           Eio.Flow.close sink)
        (fun () ->
           read_sse
             ~clock
             ~idle_timeout:0.05
             ~first_event_timeout:1.0
             ~reader
             ~on_data:(fun ~event_type:_ d ->
               payloads := d :: !payloads;
               Continue (if String.equal d "created" then Prelude else Output))
             ());
      List.rev !payloads = [ "created"; "hello" ])
  (* Control for the test above: the same stream with the same silence times
     out when the consumer reports the opening frame as [Output], and it does so
     under the inter-token idle budget, well before the first-event budget
     would have fired. *)
  ; holds "read_sse: the first output event ends the first-event wait" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      let started = Eio.Time.now clock in
      Eio.Fiber.both
        (fun () ->
           Eio.Flow.copy_string "data: created\n\n" sink;
           Eio.Time.sleep clock 0.2;
           Eio.Flow.copy_string "data: hello\n\n" sink;
           Eio.Flow.close sink)
        (fun () ->
           match
             read_sse
               ~clock
               ~idle_timeout:0.05
               ~first_event_timeout:1.0
               ~reader
               ~on_data:(fun ~event_type:_ _ -> Continue Output)
               ()
           with
           | () -> failwith "the inter-token idle budget did not fire"
           | exception Eio.Time.Timeout -> ());
      Eio.Time.now clock -. started < 1.0)
  (* NDJSON parity: the first line the consumer reports as [Prelude] keeps the
     first-event budget armed, and the output line 0.2 s later is still read. *)
  ; holds "read_ndjson: a prelude line does not end the first-event wait" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      let lines = ref [] in
      Eio.Fiber.both
        (fun () ->
           Eio.Flow.copy_string "{\"created\":true}\n" sink;
           Eio.Time.sleep clock 0.2;
           Eio.Flow.copy_string "{\"a\":1}\n" sink;
           Eio.Flow.close sink)
        (fun () ->
           read_ndjson
             ~clock
             ~idle_timeout:0.05
             ~first_event_timeout:1.0
             ~reader
             ~on_line:(fun l ->
               lines := l :: !lines;
               Continue (if String.equal l "{\"created\":true}" then Prelude else Output))
             ());
      List.rev !lines = [ "{\"created\":true}"; "{\"a\":1}" ])
  (* NDJSON parity for acceptance (a): the first-event budget must admit a silent
     prefill past idle on the Ollama NDJSON path too (reverting to short idle on
     the first line makes this fail). *)
  ; holds "read_ndjson: first_event_timeout admits a silent prefill past idle" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      let lines = ref [] in
      Eio.Fiber.both
        (fun () ->
           Eio.Time.sleep clock 0.2;
           Eio.Flow.copy_string "{\"a\":1}\n" sink;
           Eio.Flow.close sink)
        (fun () ->
           read_ndjson
             ~clock
             ~idle_timeout:0.05
             ~first_event_timeout:1.0
             ~reader
             ~on_line:(fun l ->
               lines := l :: !lines;
               Continue Output)
             ());
      List.rev !lines = [ "{\"a\":1}" ])
  (* Agent Core contract attribution: a fired deadline must name the knob that supplied
     its value. Pinning all three first-event sources plus one later phase means
     a regression to the old "always stream_idle_timeout_s" message fails here. *)
  ; holds "governing_timeout_knob: first-event names its explicit knob" (fun () ->
      governing_timeout_knob
        ~phase:Before_first_output
        ~first_event_timeout:(Some 5.0)
        ~body_timeout:(Some 9.0)
        ~idle_timeout:(Some 0.5)
      = First_event_timeout)
  ; holds "governing_timeout_knob: first-event names body when it supplied the bound" (fun () ->
      governing_timeout_knob
        ~phase:Before_first_output
        ~first_event_timeout:None
        ~body_timeout:(Some 9.0)
        ~idle_timeout:(Some 0.5)
      = Body_timeout)
  ; holds "governing_timeout_knob: first-event names idle when idle supplied the bound" (fun () ->
      governing_timeout_knob
        ~phase:Before_first_output
        ~first_event_timeout:None
        ~body_timeout:None
        ~idle_timeout:(Some 0.5)
      = Stream_idle_timeout)
  ; holds "governing_timeout_knob: after the first output the idle knob governs" (fun () ->
      governing_timeout_knob
        ~phase:After_first_output
        ~first_event_timeout:(Some 5.0)
        ~body_timeout:(Some 9.0)
        ~idle_timeout:(Some 0.5)
      = Stream_idle_timeout)
  ; holds "timeout_knob_to_param: names match the caller-facing parameters" (fun () ->
      String.equal (timeout_knob_to_param First_event_timeout) "first_event_timeout_s"
      && String.equal (timeout_knob_to_param Body_timeout) "body_timeout_s"
      && String.equal (timeout_knob_to_param Stream_idle_timeout) "stream_idle_timeout_s")
  (* P3b (production default): [first_event_timeout = None] + [body_timeout = Some
     small] + a reader that never emits a first event. Pre-fix the first-event
     wait was fully unbounded and this read hung forever (defeating Agent Core contract
     acceptance point (4)); the body_timeout fallback now bounds it. The long
     inter-token idle budget must NOT rescue it — the first-event bound does. *)
  ; holds "read_sse: body_timeout bounds the first-event wait when first_event is None" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, _sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      try
        read_sse
          ~clock
          ~idle_timeout:1.0
          ~body_timeout:0.05
          ~reader
          ~on_data:(fun ~event_type:_ _ -> Continue Output)
          ();
        false
      with
      | Eio.Time.Timeout -> true)
  ; holds "read_ndjson: body_timeout bounds the first-event wait when first_event is None" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, _sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      try
        read_ndjson
          ~clock
          ~idle_timeout:1.0
          ~body_timeout:0.05
          ~reader
          ~on_line:(fun _ -> Continue Output)
          ();
        false
      with
      | Eio.Time.Timeout -> true)
  (* P3a (premature transition): a provider that emits a leading BARE BLANK line
     before real prefill. The blank is a dispatch delimiter, not first output, so
     it must NOT switch to the short inter-token idle budget. Then it is silent
     for 0.2s (> idle 0.05, < first-event 1.0) before the real event. Reverting
     the fix (switching budgets on the blank) arms the 0.05 idle for the
     second read and this times out at 0.05s instead of admitting the prefill. *)
  ; holds "read_sse: a leading blank line does not end the first-event wait" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      let payloads = ref [] in
      Eio.Fiber.both
        (fun () ->
           Eio.Flow.copy_string "\n" sink;
           Eio.Time.sleep clock 0.2;
           Eio.Flow.copy_string "data: hello\n\n" sink;
           Eio.Flow.close sink)
        (fun () ->
           read_sse
             ~clock
             ~idle_timeout:0.05
             ~first_event_timeout:1.0
             ~reader
             ~on_data:(fun ~event_type:_ d ->
          payloads := d :: !payloads;
          Continue Output)
             ());
      List.rev !payloads = [ "hello" ])
  (* NDJSON parity for P3a: a leading blank line must not end the first-event
     wait on the Ollama NDJSON path either. *)
  ; holds "read_ndjson: a leading blank line does not end the first-event wait" (fun () ->
      Eio_main.run
      @@ fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run
      @@ fun sw ->
      let source, sink = Eio_unix.pipe sw in
      let reader = Eio.Buf_read.of_flow ~max_size:1024 source in
      let lines = ref [] in
      Eio.Fiber.both
        (fun () ->
           Eio.Flow.copy_string "\n" sink;
           Eio.Time.sleep clock 0.2;
           Eio.Flow.copy_string "{\"a\":1}\n" sink;
           Eio.Flow.close sink)
        (fun () ->
           read_ndjson
             ~clock
             ~idle_timeout:0.05
             ~first_event_timeout:1.0
             ~reader
             ~on_line:(fun l ->
               lines := l :: !lines;
               Continue Output)
             ());
      List.rev !lines = [ "{\"a\":1}" ])
  ]
;;

let suites = [ "http_stream_reader", rules ]
