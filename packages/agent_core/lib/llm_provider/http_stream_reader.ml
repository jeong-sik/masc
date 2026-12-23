(* One W3C EventSource line, parsed per spec (§9.2.6 event stream
   interpretation):
   - empty line: event dispatch boundary
   - line starting with ':': comment (keepalive)
   - otherwise "name[:[ ]value]": a field; exactly one leading space is
     stripped from the value, and a line with no ':' is a field with an
     empty value.
   The previous implementation matched the literal prefixes "event: " /
   "data: " with index arithmetic, silently dropping spec-valid lines
   like "data:foo" (no space after the colon) — a provider or proxy
   that omits the optional space would make the whole stream vanish
   without a trace. *)
(* The field NAME is wire syntax; it is parsed into this closed type at the
   protocol boundary so no later stage compares strings again. Only [event] and
   [data] drive the state machine: EventSource also defines [id] and [retry],
   which this client does not implement (no reconnection), and the spec
   requires unknown names to be ignored — all three are the same thing to every
   reader below, so they share one constructor. *)
type sse_line =
  | Sse_blank
  | Sse_comment
  | Sse_event_type of string
  | Sse_data of string
  | Sse_ignored_field

(* What one dispatched event or line carried, as only the consumer's parser
   can tell. The reader keeps the first-event budget armed until the consumer
   reports the first [Output] and arms the inter-token idle budget after it.
   A provider's opening frame is not output: Responses sends
   [response.created] and Anthropic sends [message_start] before prefill and
   before any reasoning, so a reader that switched budgets on the first data
   line put a silent prefill under the short inter-token bound (gpt-5.6-luna,
   2026-09-10: "stream_idle_timeout_s deadline exceeded while
   awaiting_first_delta" 164 s into a turn). *)
type dispatched_event =
  | Prelude
  | Output

(* What the consumer wants after one dispatched event or line. A consumer that
   has stopped consuming must also stop the read, or the socket keeps
   delivering a body nobody reads until the provider finishes or a deadline
   fires — the caller pays for tokens it discards and the connection is held
   for the whole of it. Returned rather than asked for through a predicate so
   no caller can omit the decision; the same value carries what the event was,
   so no caller can omit that either. *)
type stream_continuation =
  | Continue of dispatched_event
  | Stop

(* WHATWG HTML 9.2.6 joins multiple [data] fields of one event with a single
   LF. Defined once so the size check below charges exactly what the join
   appends. *)
let sse_data_join_separator = "\n"

let classify_sse_field ~name ~value =
  match name with
  | "event" -> Sse_event_type value
  | "data" -> Sse_data value
  | _ -> Sse_ignored_field
;;

let parse_sse_line line =
  if String.length line = 0
  then Sse_blank
  else (
    match String.index_opt line ':' with
    | Some 0 -> Sse_comment
    | None -> classify_sse_field ~name:line ~value:""
    | Some i ->
      let value_start =
        if String.length line > i + 1 && line.[i + 1] = ' ' then i + 2 else i + 1
      in
      classify_sse_field
        ~name:(String.sub line 0 i)
        ~value:(String.sub line value_start (String.length line - value_start)))
;;

(* [Eio.Buf_read.line] accepts LF and CRLF, while EventSource also accepts a
   lone CR. Keep the bounded, cancellable buffered reader and consume all
   three legal line endings at this protocol boundary. An unterminated final
   line is returned once so [read_sse] can discard it as incomplete at EOF. *)
let read_sse_line reader =
  let line = Eio.Buf_read.take_while (fun ch -> ch <> '\n' && ch <> '\r') reader in
  match Eio.Buf_read.peek_char reader with
  | None -> if String.equal line "" then raise End_of_file else line
  | Some terminator ->
    (* [take_while] stopped, so [terminator] is LF or CR. *)
    Eio.Buf_read.char terminator reader;
    (if Char.equal terminator '\r'
     then
       match Eio.Buf_read.peek_char reader with
       | Some '\n' -> Eio.Buf_read.char '\n' reader
       | Some _ | None -> ());
    line
;;

let strip_initial_utf8_bom line =
  if
    String.length line >= 3 && line.[0] = '\xEF' && line.[1] = '\xBB' && line.[2] = '\xBF'
  then String.sub line 3 (String.length line - 3)
  else line
;;

let idle_timeout_without_clock site =
  invalid_arg
    (site
     ^ ": idle_timeout is set but no clock was supplied — the idle deadline would be \
        silently disarmed (pass ?clock, or drop ?idle_timeout)")
;;

let first_event_timeout_without_clock site =
  invalid_arg
    (site
     ^ ": a first-event bound (first_event_timeout or its body_timeout fallback) is set \
        but no clock was supplied — the first-event deadline would be silently disarmed \
        (pass ?clock, or drop the timeout)")
;;

let require_clock_when_idle ~site ~clock ~idle_timeout =
  match clock, idle_timeout with
  | None, Some _ ->
    (* Fail-loud contract: a configured idle deadline with no clock used
       to silently disarm and leave a stalled stream blocking forever
       (the read_sse idle-disarm bug family). Misconfiguration must fail
       at the call site, not at 3 a.m. as a hung fiber. *)
    idle_timeout_without_clock site
  | Some _, _ | None, None -> ()
;;

(* Agent Core contract: same fail-loud contract for the first-event (TTFT/prefill)
   deadline. Either an explicit [first_event_timeout] OR the [body_timeout]
   fallback that now backs it (see [armed_budget]) would
   silently disarm without a clock, leaving the prefill wait unbounded. The
   all-[None] case configures no first-event deadline at all, so there is
   nothing to disarm and nothing to reject. *)
let require_clock_when_first_event ~site ~clock ~first_event_timeout ~body_timeout =
  match clock with
  | Some _ -> ()
  | None ->
    (match first_event_timeout, body_timeout with
     | Some _, _ | None, Some _ -> first_event_timeout_without_clock site
     | None, None -> ())
;;

(* Agent Core contract: the caller-supplied knob a streaming deadline came from.
   Carried so a fired timeout can name the budget the operator must tune,
   rather than always blaming the inter-token idle knob. *)
type timeout_knob =
  | First_event_timeout
  | Body_timeout
  | Stream_idle_timeout

let timeout_knob_to_param = function
  | First_event_timeout -> "first_event_timeout_s"
  | Body_timeout -> "body_timeout_s"
  | Stream_idle_timeout -> "stream_idle_timeout_s"
;;

(* Resolution outcome for the first-event wait: either a bound with the knob it
   came from, or no bound at all. Keeping the knob attached to the value is what
   lets attribution reuse the resolver instead of re-deriving the precedence. *)
type first_event_bound =
  | Bounded of
      { knob : timeout_knob
      ; seconds : float
      }
  | Unarmed

(* Agent Core contract §4.2: resolve the effective first-event (TTFT/prefill) bound.
   Every arm returns a caller-supplied value — this function never invents a
   deadline of its own:

   - explicit [first_event_timeout] wins;
   - else [body_timeout], the total body budget callers already wire, but which
     did not reach the streaming reader before this fix (the production shape
     the RFC exists to repair: a long prefill bounded by the long budget
     instead of the short inter-token one);
   - else [idle_timeout], preserving the pre-RFC bound for callers that wired
     only an idle deadline — before this change that value also bounded the
     first event, and silently widening it would be an unrequested behaviour
     change;
   - else [None]: the caller configured no deadline on any channel, so the
     first-event wait stays unarmed exactly as it was. Inventing a default
     here would re-introduce the provider idle defaults that were deliberately
     removed (see [removed_provider_idle_defaults_upper_bound_s] in the
     streaming tests) and would be a hardcoded magic number besides.

   A dead connect on the all-[None] path is bounded by the connect timeout and
   by the caller's own total-call deadline, not by a budget this layer makes
   up. *)
let resolve_first_event_bound ~first_event_timeout ~body_timeout ~idle_timeout =
  match first_event_timeout, body_timeout, idle_timeout with
  | Some seconds, _, _ -> Bounded { knob = First_event_timeout; seconds }
  | None, Some seconds, _ -> Bounded { knob = Body_timeout; seconds }
  | None, None, Some seconds -> Bounded { knob = Stream_idle_timeout; seconds }
  | None, None, None -> Unarmed
;;

(* Which budget the reader had armed when a deadline fired. The reader moves
   from the first one to the second when the consumer reports its first
   [Output]; the consumer that names the knob passes the phase it derived from
   the same report, so the message cannot drift from the behaviour. *)
type budget_phase =
  | Before_first_output
  | After_first_output

(* Agent Core contract: name the knob whose value produced the deadline that fired, so
   an operator tunes the budget that actually governs. Derived from the SAME
   resolver as the armed bound — the precedence chain exists in exactly one
   place. Only the wait for the first output can be governed by something
   other than the idle knob; after it every read is inter-token idle by
   construction. *)
let governing_timeout_knob ~phase ~first_event_timeout ~body_timeout ~idle_timeout =
  match phase with
  | Before_first_output ->
    (match resolve_first_event_bound ~first_event_timeout ~body_timeout ~idle_timeout with
     | Bounded { knob; _ } -> knob
     | Unarmed -> Stream_idle_timeout)
  | After_first_output -> Stream_idle_timeout
;;

(* What one read is bounded by. The inter-line idle budget is a gap: every
   payload line starts it again. The first-event and body budgets are totals:
   they run from the first body read and no line extends them, so an opening
   frame or a keepalive payload cannot hold open a stream that never
   produces. When [idle_timeout] is the only value supplied it also bounds
   the first event, and it keeps its gap meaning there: that is the pre-RFC
   bound those callers had. *)
type armed_budget =
  | Gap of float
  | Total of float

let armed_budget ~phase ~first_event_timeout ~body_timeout ~idle_timeout =
  match phase with
  | After_first_output -> Option.map (fun seconds -> Gap seconds) idle_timeout
  | Before_first_output ->
    (match resolve_first_event_bound ~first_event_timeout ~body_timeout ~idle_timeout with
     | Bounded { knob = First_event_timeout | Body_timeout; seconds } -> Some (Total seconds)
     | Bounded { knob = Stream_idle_timeout; seconds } -> Some (Gap seconds)
     | Unarmed -> None)
;;

(* Run [read] inside what is left of the budget measured from [anchor],
   taking the anchor now when none is set, and raise [Eio.Time.Timeout] when
   the budget ends it.

   A read that started inside the budget and finished stands, even when it
   finished in the pass the budget ran out: what it read had been asked for
   in time. A read that starts once the budget has run out stands only when
   it never waited for the flow -- the bytes were already in a buffer between
   the socket and here, such as the delimiter that came with a first token,
   or a whole first event the response's opening chunk carried. A read that
   waited does not stand: a submitted read can still complete after its fiber
   was cancelled (io_uring hands over the bytes the kernel had already been
   asked for), so a stream that kept sending would otherwise outlast a total
   budget line by line.

   Whether it waited is what the cancellation says. The budget's arm cancels
   this read when it wins, and a read that took bytes already in hand never
   reaches a scheduling point to be cancelled at. Counting bytes named the
   wrong thing: this reader's buffer is the last of four between the socket
   and the parser, and a first token still sitting in the cohttp connection's
   buffer arrives here as new bytes. *)
let read_within_budget ~clock ~anchor ~seconds read =
  let anchored_at =
    match !anchor with
    | Some t -> t
    | None ->
      let t = Eio.Time.now clock in
      anchor := Some t;
      t
  in
  let remaining = anchored_at +. seconds -. Eio.Time.now clock in
  match
    Under_deadline.run clock remaining (fun () ->
      let line = read () in
      line, Eio.Fiber.is_cancelled ())
  with
  | Error `Timeout -> raise Eio.Time.Timeout
  | Ok (line, waited_for_the_flow) ->
    if Float.compare remaining 0. > 0 || not waited_for_the_flow
    then line
    else raise Eio.Time.Timeout
;;

(* A payload line was read under [budget]: a gap starts again, a total does
   not move. *)
let renew_after_payload ~anchor = function
  | Some (Gap _) -> anchor := None
  | Some (Total _) | None -> ()
;;

(* The consumer reported its first [Output]. Leaving a total budget, the gap
   budget measures from this moment, not from the first body read the total
   ran from; a gap budget before the first output is the same gap after it
   and keeps its anchor. *)
let enter_after_first_output ~phase ~anchor ~first_event_timeout ~body_timeout ~idle_timeout =
  match !phase with
  | After_first_output -> ()
  | Before_first_output ->
    phase := After_first_output;
    (match
       armed_budget
         ~phase:Before_first_output
         ~first_event_timeout
         ~body_timeout
         ~idle_timeout
     with
     | Some (Total _) -> anchor := None
     | Some (Gap _) | None -> ())
;;

exception
  Sse_event_too_large of
    { actual_bytes : int
    ; limit_bytes : int
    }

let read_sse
      ?clock
      ?idle_timeout
      ?first_event_timeout
      ?body_timeout
      ?(max_event_bytes = Api_common.max_response_body)
      ?(max_bodiless_body_bytes = 64 * 1024)
      ~reader
      ~on_data
      ?on_bodiless_body
      ()
  =
  let site = "read_sse" in
  if max_event_bytes <= 0 then invalid_arg "read_sse: max_event_bytes must be positive";
  if max_bodiless_body_bytes <= 0
  then invalid_arg "read_sse: max_bodiless_body_bytes must be positive";
  require_clock_when_idle ~site ~clock ~idle_timeout;
  require_clock_when_first_event ~site ~clock ~first_event_timeout ~body_timeout;
  (* SSE keepalive comments carry no payload. Skipping them inside the
     SAME budgeted read preserves the armed deadline so a
     provider that emits only keepalives still trips it when no real event
     arrives.
     Agent Core contract: the wait for the consumer's first [Output] is the
     time-to-first-token (prefill) window; bound it with
     [first_event_timeout] (a separate, larger liveness budget) rather than
     the short [idle_timeout], which arms only after that first output for
     inter-token idle. Which event is output is the consumer's call, returned
     from [on_data]: a provider's opening frame ([response.created],
     [message_start]) arrives before prefill and keeps this window armed. A
     silent prefill on a large context is slow-but-alive, not a hang, so it
     must not be cut by the inter-token idle value. When
     [first_event_timeout] is [None] the first-event wait falls back to
     [body_timeout] (the total body budget already wired by the caller), then to [idle_timeout] — the
     pre-RFC bound, kept so callers that wired only an idle deadline keep
     exactly their previous behaviour (see [armed_budget]).
     With nothing wired the wait stays unarmed, as before. Inter-token idle
     still guards once the stream produces. *)
  let phase = ref Before_first_output in
  (* The armed budget is anchored, never per read (see [armed_budget]). A
     total budget (first-event or body) is anchored at the first body read
     and nothing moves it, so an opening frame, a keepalive payload or any
     other event the consumer reports as [Prelude] does not buy the provider
     another full budget. A gap budget is anchored at the last PAYLOAD-bearing
     line: comments are consumed inside one window, [id]/[retry]/unknown
     fields and bare dispatch delimiters carry no payload either, and a
     per-read window would let a provider hold the stream open forever by
     emitting one ignorable line just under each budget. A blank delimiter
     cannot simply be swallowed inside the window (it must still reach [loop]
     to dispatch and to reset the event type), so the anchor, not the filter,
     is what closes that shape. *)
  let budget_anchor = ref None in
  let first_line = ref true in
  (* A 200 response the caller accepted as SSE sometimes carries no [data:]
     payload at all: some providers and gateways answer with a bare JSON
     error object instead of an event stream. Retain those raw lines -- only
     while no data payload has been dispatched, and only under
     [max_bodiless_body_bytes] -- so [on_bodiless_body] can read the envelope
     at EOF instead of the stream failing as merely incomplete. A body over
     the cap, or any dispatched data, drops the retention: the callback never
     sees a truncated body. *)
  let data_dispatched = ref false in
  let bodiless_body = Buffer.create 256 in
  let bodiless_body_over_cap = ref false in
  let read_protocol_line () =
    let line = read_sse_line reader in
    let line =
      if !first_line
      then (
        first_line := false;
        strip_initial_utf8_bom line)
      else line
    in
    (match on_bodiless_body with
     | None -> ()
     | Some _ ->
       if (not !data_dispatched) && not !bodiless_body_over_cap
       then (
         let added = String.length line + 1 in
         if Buffer.length bodiless_body + added > max_bodiless_body_bytes
         then bodiless_body_over_cap := true
         else (
           Buffer.add_string bodiless_body line;
           Buffer.add_char bodiless_body '\n')));
    line
  in
  let read_meaningful_line () =
    let rec inner () =
      match parse_sse_line (read_protocol_line ()) with
      | Sse_comment -> inner ()
      | (Sse_blank | Sse_event_type _ | Sse_data _ | Sse_ignored_field) as parsed ->
        parsed
    in
    let budget =
      armed_budget ~phase:!phase ~first_event_timeout ~body_timeout ~idle_timeout
    in
    let parsed =
      match clock, budget with
      | Some c, Some (Gap seconds | Total seconds) ->
        read_within_budget ~clock:c ~anchor:budget_anchor ~seconds inner
      | Some _, None -> inner ()
      (* No clock: nothing can be armed. Misconfiguration (an explicit
         deadline without a clock) already failed loud at entry, so this is
         the no-config default — best-effort read, unchanged pre-timeout
         behaviour. *)
      | None, _ -> inner ()
    in
    (* Nothing renews a budget here. A data field is provider bytes, not model
       output -- a keep-alive carries one, and renewing on it let a provider
       hold an open stream for the whole turn while producing nothing. Only
       the consumer can tell production from a keep-alive, so renewal happens
       per dispatched event in [dispatch_event]: before the first output any
       event renews a gap standing in for the first-event bound, after it only
       production does. A total budget is not renewed at all: it runs to the
       first output whatever arrives in between. *)
    parsed
  in
  let current_event_type = ref None in
  let data_buffer = Buffer.create 256 in
  let data_seen = ref false in
  let dispatch_event () =
    let continuation =
      if !data_seen
      then (
        let continuation =
          on_data ~event_type:!current_event_type (Buffer.contents data_buffer)
        in
        Buffer.clear data_buffer;
        data_seen := false;
        (* The stream has a body now: retention has no reader left, so drop
           what it held rather than carrying it to EOF. *)
        data_dispatched := true;
        Buffer.clear bodiless_body;
        let renew_gap () =
          renew_after_payload
            ~anchor:budget_anchor
            (armed_budget ~phase:!phase ~first_event_timeout ~body_timeout ~idle_timeout)
        in
        let phase_before_dispatch = !phase in
        (match continuation with
         | Continue Output ->
           enter_after_first_output
             ~phase
             ~anchor:budget_anchor
             ~first_event_timeout
             ~body_timeout
             ~idle_timeout;
           (* Production is what an inter-token gap measures between, so this
              is where that gap starts again. [renew_after_payload] leaves a
              total budget alone. *)
           renew_gap ()
         | Continue Prelude ->
           (* Before the first output there is no production to measure
              between: a gap standing in for the first-event bound is the wait
              for the provider to send anything, and any event it sends
              renews it. Demanding production there would turn that gap into a
              total. After the first output the gap measures between
              productions, and a keep-alive is not one. *)
           (match phase_before_dispatch with
            | Before_first_output -> renew_gap ()
            | After_first_output -> ())
         | Stop -> ());
        continuation)
      else Continue Prelude
    in
    current_event_type := None;
    continuation
  in
  let rec loop () =
    match read_meaningful_line () with
    | Sse_blank ->
      (* The blank line is the EventSource dispatch boundary. Multiple data
         fields in one event are joined with a single LF; dispatching each
         field independently would hand a JSON-lines fragment to a parser and
         silently violate the SSE contract. *)
      (* [Stop] ends the read here, before the next blocking read, so the
         consumer's decision and the socket's lifetime are the same event. *)
      (match dispatch_event () with
       | Stop -> ()
       | Continue (Output | Prelude) -> loop ())
    | Sse_comment ->
      (* Filtered inside [read_meaningful_line]. *)
      loop ()
    | Sse_event_type value ->
      (* An empty event field restores the default "message" event type. The
         callback represents that default as [None], matching a missing field. *)
      current_event_type := if String.equal value "" then None else Some value;
      loop ()
    | Sse_data value ->
      (* Charge the join separator too: the bound must cover exactly what
         [dispatch_event] will hand out, and it is checked BEFORE the append so
         the accumulator never holds an over-limit payload. *)
      let added_bytes =
        String.length value
        + if !data_seen then String.length sse_data_join_separator else 0
      in
      let actual_bytes = Buffer.length data_buffer + added_bytes in
      if actual_bytes > max_event_bytes
      then raise (Sse_event_too_large { actual_bytes; limit_bytes = max_event_bytes });
      if !data_seen then Buffer.add_string data_buffer sse_data_join_separator;
      Buffer.add_string data_buffer value;
      (* Empty data is still observed: [data:] sets the data flag even when
         its value is empty, so the blank boundary dispatches an empty
         payload instead of making protocol garbage invisible. *)
      data_seen := true;
      loop ()
    | Sse_ignored_field ->
      (* [id] / [retry] / unknown names, already classified at the parse
         boundary. They do not re-anchor the armed budget. *)
      loop ()
    | exception End_of_file ->
      (* An event without its blank dispatch boundary is incomplete. The
         stream accumulator will fail closed when no terminal marker arrives;
         do not invent a final event at EOF. *)
      (match on_bodiless_body with
       | Some on_bodiless_body
         when not !data_dispatched && not !bodiless_body_over_cap ->
         on_bodiless_body (Buffer.contents bodiless_body)
       | Some _ | None -> ());
      ()
  in
  loop ()
;;

(** Read NDJSON-formatted lines from a reader (one JSON object per line).
    Skips blank lines so a trailing newline does not yield an empty payload.
    Returns normally on [End_of_file].

    When [clock] and [idle_timeout] are both set, a stalled stream raises
    [Eio.Time.Timeout] after [idle_timeout] seconds of silence measured from
    the last non-blank line; a blank line does not renew it.

    Agent Core contract: the wait for the first line the consumer reports as
    [Output] is the time-to-first-event (TTFT / prefill) window. It is bounded
    by [first_event_timeout] when set, otherwise by [body_timeout], and then
    it is one window from the first body read that a blank line or a line
    reported as [Prelude] neither ends nor extends. With neither set it falls
    back to [idle_timeout] (the pre-RFC bound), which keeps its gap meaning,
    and stays unarmed when the caller wired none of them. The idle budget
    arms after that first [Output] (SSE parity, see [armed_budget]). *)
let read_ndjson
      ?clock
      ?idle_timeout
      ?first_event_timeout
      ?body_timeout
      ~reader
      ~on_line
      ()
  =
  let site = "read_ndjson" in
  require_clock_when_idle ~site ~clock ~idle_timeout;
  require_clock_when_first_event ~site ~clock ~first_event_timeout ~body_timeout;
  let phase = ref Before_first_output in
  (* Anchored like [read_sse] (see [armed_budget]); a non-blank line is the
     payload, so a blank line renews no budget. *)
  let budget_anchor = ref None in
  let read_line () =
    let budget =
      armed_budget ~phase:!phase ~first_event_timeout ~body_timeout ~idle_timeout
    in
    let line =
      match clock, budget with
      | Some c, Some (Gap seconds | Total seconds) ->
        read_within_budget ~clock:c ~anchor:budget_anchor ~seconds (fun () ->
          Eio.Buf_read.line reader)
      | Some _, None -> Eio.Buf_read.line reader
      (* No clock: nothing can be armed. See [read_sse] for why this is
         best-effort rather than a loud failure here. *)
      | None, _ -> Eio.Buf_read.line reader
    in
    line
  in
  let renew_gap () =
    renew_after_payload
      ~anchor:budget_anchor
      (armed_budget ~phase:!phase ~first_event_timeout ~body_timeout ~idle_timeout)
  in
  let rec loop () =
    match read_line () with
    | "" -> loop ()
    | line ->
      let phase_before_dispatch = !phase in
      (match on_line line with
       | Stop -> ()
       | Continue Output ->
         enter_after_first_output
           ~phase
           ~anchor:budget_anchor
           ~first_event_timeout
           ~body_timeout
           ~idle_timeout;
         (* Production renews the inter-token idle gap; [renew_after_payload]
            leaves a total budget alone. Mirrors [read_sse]. *)
         renew_gap ();
         loop ()
       | Continue Prelude ->
         (* Before the first output, a gap standing in for the first-event
            bound renews on any line; after the first output, Prelude/empty
            chunks must NOT reset [idle_timeout] indefinitely. *)
         (match phase_before_dispatch with
          | Before_first_output -> renew_gap ()
          | After_first_output -> ());
         loop ())
    | exception End_of_file -> ()
  in
  loop ()
;;

[@@@coverage off]

(* ── read_ndjson idle_timeout tests ──────────────────── *)

let%test "read_ndjson: no clock/idle_timeout preserves default behaviour" =
  Eio_main.run (fun _env ->
    let flow = Eio.Flow.string_source "{\"a\":1}\n{\"b\":2}\n" in
    let reader = Eio.Buf_read.of_flow ~max_size:1024 flow in
    let lines = ref [] in
    read_ndjson ~reader ~on_line:(fun l ->
      lines := l :: !lines;
      Continue Output) ();
    List.rev !lines = [ "{\"a\":1}"; "{\"b\":2}" ])
;;

let%test "read_ndjson: idle_timeout fires when stream stalls mid-read" =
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
  | Eio.Time.Timeout -> true
;;

(* ── read_sse idle_timeout tests ──────────────────────── *)

let%test "read_sse: no clock/idle_timeout preserves default behaviour" =
  Eio_main.run (fun _env ->
    let flow = Eio.Flow.string_source "data: hello\n\ndata: world\n\n" in
    let reader = Eio.Buf_read.of_flow ~max_size:1024 flow in
    let payloads = ref [] in
    read_sse ~reader ~on_data:(fun ~event_type:_ d ->
      payloads := d :: !payloads;
      Continue Output) ();
    List.rev !payloads = [ "hello"; "world" ])
;;

let%test "read_sse: on_bodiless_body fires for a body with no data payload" =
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
    !data_calls = 0 && !bodiless = Some (body ^ "\n"))
;;

let%test "read_sse: on_bodiless_body stays silent once data is dispatched" =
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
    !data_calls = 1 && !bodiless_calls = 0)
;;

let%test "read_sse: on_bodiless_body never sees a truncated body" =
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
    !bodiless_calls = 0)
;;

let%test "read_sse: idle_timeout fires when stream stalls mid-read" =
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
  | Eio.Time.Timeout -> true
;;

(* ── Agent Core contract: first_event_timeout (TTFT/prefill) tests ── *)

(* Acceptance (a): a silent prefill that produces its first event AFTER the
   short inter-token idle but WITHIN the first-event budget must succeed —
   NOT be cancelled as a first-token timeout. Reverting the change (using the
   short idle for the first event) makes this test fail: the 0.2s silent
   prefill exceeds the 0.05s idle. *)
let%test "read_sse: first_event_timeout admits a silent prefill past idle" =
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
  List.rev !payloads = [ "hello" ]
;;

(* Acceptance (b): no first event ever arrives — the short first-event budget
   still guards a dead connect even though the inter-token idle budget is
   long. *)
let%test "read_sse: first_event_timeout fires when no first event arrives" =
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
  | Eio.Time.Timeout -> true
;;

(* Acceptance (c): after the first event, inter-token idle still guards a
   stalled active stream — unchanged behaviour. The first-event budget (1.0)
   is long; the idle budget (0.05) is what fires once the stream has
   produced. *)
let%test "read_sse: idle_timeout still guards after the first event" =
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
  | Eio.Time.Timeout -> true
;;

(* The consumer, not the transport, says when the stream has produced. A
   Responses stream opens with [response.created] and an Anthropic stream with
   [message_start] before prefill; a reader that switched budgets on that
   first data line put the silent prefill under the short inter-token idle
   (gpt-5.6-luna, 2026-09-10, 164 s: "stream_idle_timeout_s deadline exceeded
   while awaiting_first_delta"). Here the first event is reported as
   [Prelude], the stream is then silent for 0.2 s (> idle 0.05, < first-event
   1.0), and the output event that follows must still be delivered. *)
let%test "read_sse: a prelude event does not end the first-event wait" =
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
  List.rev !payloads = [ "created"; "hello" ]
;;

(* Control for the test above: the same stream with the same silence times
   out when the consumer reports the opening frame as [Output], and it does so
   under the inter-token idle budget, well before the first-event budget
   would have fired. *)
let%test "read_sse: the first output event ends the first-event wait" =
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
  Eio.Time.now clock -. started < 1.0
;;

(* NDJSON parity: the first line the consumer reports as [Prelude] keeps the
   first-event budget armed, and the output line 0.2 s later is still read. *)
let%test "read_ndjson: a prelude line does not end the first-event wait" =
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
  List.rev !lines = [ "{\"created\":true}"; "{\"a\":1}" ]
;;

(* NDJSON parity for acceptance (a): the first-event budget must admit a silent
   prefill past idle on the Ollama NDJSON path too (reverting to short idle on
   the first line makes this fail). *)
let%test "read_ndjson: first_event_timeout admits a silent prefill past idle" =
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
  List.rev !lines = [ "{\"a\":1}" ]
;;

(* ── Agent Core contract review: effective first-event bound resolution ── *)

(* The pure resolver is the deterministic seam for the fallback policy and for
   what each fallback means: one test per arm of the precedence chain
   [first_event > body > idle > unarmed], so a reordering, a re-introduced
   built-in default or an idle fallback that stops being a gap fails here
   rather than in a timing-dependent I/O test. The I/O tests below prove that
   a resolved bound actually arms the first-event wait through
   [read_sse]/[read_ndjson]. *)
let%test "armed_budget: explicit first_event wins over body and idle, as a total" =
  armed_budget
    ~phase:Before_first_output
    ~first_event_timeout:(Some 5.0)
    ~body_timeout:(Some 9.0)
    ~idle_timeout:(Some 0.5)
  = Some (Total 5.0)
;;

let%test "armed_budget: falls back to body_timeout over idle, as a total" =
  armed_budget
    ~phase:Before_first_output
    ~first_event_timeout:None
    ~body_timeout:(Some 3.0)
    ~idle_timeout:(Some 0.5)
  = Some (Total 3.0)
;;

(* Pre-RFC behaviour preservation: with only an idle deadline wired, that value
   bounded the first event too, as a gap every payload line renews. Widening
   it, or turning it into a total, would be an unrequested behaviour change
   for every such caller. *)
let%test "armed_budget: falls back to idle when it is the only bound, as a gap" =
  armed_budget
    ~phase:Before_first_output
    ~first_event_timeout:None
    ~body_timeout:None
    ~idle_timeout:(Some 0.5)
  = Some (Gap 0.5)
;;

(* Guards the removed provider idle defaults: with nothing wired the resolver
   must stay unarmed rather than invent a bound of its own. *)
let%test "armed_budget: all-None stays unarmed" =
  armed_budget
    ~phase:Before_first_output
    ~first_event_timeout:None
    ~body_timeout:None
    ~idle_timeout:None
  = None
;;

let%test "armed_budget: after the first output only the idle gap is armed" =
  armed_budget
    ~phase:After_first_output
    ~first_event_timeout:(Some 5.0)
    ~body_timeout:(Some 9.0)
    ~idle_timeout:(Some 0.5)
  = Some (Gap 0.5)
;;

(* Agent Core contract attribution: a fired deadline must name the knob that supplied
   its value. Pinning all three first-event sources plus one later phase means
   a regression to the old "always stream_idle_timeout_s" message fails here. *)
let%test "governing_timeout_knob: first-event names its explicit knob" =
  governing_timeout_knob
    ~phase:Before_first_output
    ~first_event_timeout:(Some 5.0)
    ~body_timeout:(Some 9.0)
    ~idle_timeout:(Some 0.5)
  = First_event_timeout
;;

let%test "governing_timeout_knob: first-event names body when it supplied the bound" =
  governing_timeout_knob
    ~phase:Before_first_output
    ~first_event_timeout:None
    ~body_timeout:(Some 9.0)
    ~idle_timeout:(Some 0.5)
  = Body_timeout
;;

let%test "governing_timeout_knob: first-event names idle when idle supplied the bound" =
  governing_timeout_knob
    ~phase:Before_first_output
    ~first_event_timeout:None
    ~body_timeout:None
    ~idle_timeout:(Some 0.5)
  = Stream_idle_timeout
;;

let%test "governing_timeout_knob: after the first output the idle knob governs" =
  governing_timeout_knob
    ~phase:After_first_output
    ~first_event_timeout:(Some 5.0)
    ~body_timeout:(Some 9.0)
    ~idle_timeout:(Some 0.5)
  = Stream_idle_timeout
;;

let%test "timeout_knob_to_param: names match the caller-facing parameters" =
  String.equal (timeout_knob_to_param First_event_timeout) "first_event_timeout_s"
  && String.equal (timeout_knob_to_param Body_timeout) "body_timeout_s"
  && String.equal (timeout_knob_to_param Stream_idle_timeout) "stream_idle_timeout_s"
;;

(* P3b (production default): [first_event_timeout = None] + [body_timeout = Some
   small] + a reader that never emits a first event. Pre-fix the first-event
   wait was fully unbounded and this read hung forever (defeating Agent Core contract
   acceptance point (4)); the body_timeout fallback now bounds it. The long
   inter-token idle budget must NOT rescue it — the first-event bound does. *)
let%test "read_sse: body_timeout bounds the first-event wait when first_event is None" =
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
  | Eio.Time.Timeout -> true
;;

let%test "read_ndjson: body_timeout bounds the first-event wait when first_event is None" =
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
  | Eio.Time.Timeout -> true
;;

(* P3a (premature transition): a provider that emits a leading BARE BLANK line
   before real prefill. The blank is a dispatch delimiter, not first output, so
   it must NOT switch to the short inter-token idle budget. Then it is silent
   for 0.2s (> idle 0.05, < first-event 1.0) before the real event. Reverting
   the fix (switching budgets on the blank) arms the 0.05 idle for the
   second read and this times out at 0.05s instead of admitting the prefill. *)
let%test "read_sse: a leading blank line does not end the first-event wait" =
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
  List.rev !payloads = [ "hello" ]
;;

(* NDJSON parity for P3a: a leading blank line must not end the first-event
   wait on the Ollama NDJSON path either. *)
let%test "read_ndjson: a leading blank line does not end the first-event wait" =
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
  List.rev !lines = [ "{\"a\":1}" ]
;;
