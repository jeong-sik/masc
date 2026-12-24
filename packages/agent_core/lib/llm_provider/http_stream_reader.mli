(** Reads a provider's stream, SSE or NDJSON, and holds each wait to its budget. *)

(** Agent Core contract: the caller-supplied knob a streaming deadline came from. A
    fired timeout names this knob so the operator tunes the budget that
    actually governed the phase, instead of always being pointed at the
    inter-token idle one. *)
type timeout_knob =
  | First_event_timeout
  | Body_timeout
  | Stream_idle_timeout

(** Parameter name of [timeout_knob], as callers spell it. *)
val timeout_knob_to_param : timeout_knob -> string

(** Which budget the reader had armed when a deadline fired: the first-event
    budget until the consumer reports its first [Output], the inter-token idle
    budget after it. The consumer derives the phase from the same report it
    returned to the reader, so the knob it names cannot drift from the bound
    that fired. *)
type budget_phase =
  | Before_first_output
  | After_first_output

(** Which knob governs a timeout fired in [phase]. For
    [Before_first_output] this follows the same precedence chain that arms
    the first-event wait ([first_event_timeout] > [body_timeout] >
    [idle_timeout]); [After_first_output] is inter-token idle by
    construction. *)
val governing_timeout_knob
  :  phase:budget_phase
  -> first_event_timeout:float option
  -> body_timeout:float option
  -> idle_timeout:float option
  -> timeout_knob

(** Read SSE-formatted lines from a reader.

    Field lines are parsed per the W3C EventSource grammar
    ("name[:[ ]value]" — at most one leading space stripped from the
    value), so both [data: x] and [data:x] dispatch. [event:] sets the
    current event type; [data:] payloads (including empty ones) go to
    [on_data]; [id]/[retry] and unknown field names are ignored; a
    blank line resets the event type. Returns normally on
    [End_of_file].

    [on_data] runs OUTSIDE the idle-timeout window: it must not block —
    a parked handler silences the idle deadline for the whole stream.

    When both [clock] and [idle_timeout] are supplied, raises
    [Eio.Time.Timeout] if no line arrives within [idle_timeout]
    seconds. The deadline resets after each successful meaningful
    line, so this bounds inter-event idle — not total stream
    duration. SSE keepalive comments (lines starting with [:]) are
    skipped inside the same timeout window — they do NOT reset the
    deadline, so a stream of pure keepalives still trips
    [idle_timeout]. Supplying [idle_timeout] WITHOUT [clock] raises
    [Invalid_argument]: that combination used to silently disarm the
    deadline. Wrapped by {!with_post_stream} the timeout should be
    caught by the caller and surfaced as
    [TimeoutError { phase = Stream_idle state; _ }] so downstream
    policy can see which stream state stalled.

    Agent Core contract: [first_event_timeout], when supplied (with [clock]),
    bounds the wait for the first event the consumer reports as [Output] —
    the time-to-first-token (prefill) window — separately from
    [idle_timeout], which arms only after that first output for inter-token
    idle. A silent prefill on a large context is slow-but-alive, not a hang,
    so it must not be cut by the short [idle_timeout] value. The reader
    cannot tell output from a provider's opening frame, so it does not try:
    the consumer returns [Continue Output] or [Continue Prelude] from
    [on_data] and the reader switches budgets on the first [Output]. A
    first-event budget from [first_event_timeout] or [body_timeout] is one
    window from the first body read to that [Output]: an [event] field, a
    bare blank line, a keepalive comment and a [Prelude] event neither end it
    nor extend it, so it bounds the whole wait for the first token, as its
    name says. Ending it on any of them would replace the caller's
    first-event bound with the shorter inter-token one before the model
    produced anything, and when only [first_event_timeout] is wired it would
    leave the read unarmed entirely; extending it on any of them would let a
    provider that never produces hold the stream open with one prelude frame
    per budget.
    The effective bound is resolved from caller-supplied values only, in the
    order [first_event_timeout] > [body_timeout] (the caller's total body
    budget) > [idle_timeout] (the pre-RFC bound, kept so callers that wired
    only an idle deadline keep their previous behaviour: it stays a gap bound
    that every payload line renews, before the first [Output] as after it).
    With none of the
    three supplied the first-event wait stays unarmed, exactly as before this
    change: this function never invents a deadline of its own. Inter-token
    idle still guards once the stream produces. Supplying
    [first_event_timeout] or [body_timeout] WITHOUT [clock] raises
    [Invalid_argument] (same silent-disarm guard as [idle_timeout]). *)
exception
  Sse_event_too_large of
    { actual_bytes : int
    ; limit_bytes : int
    }
(** Raised before an SSE event payload exceeds [max_event_bytes]. *)

(** What one dispatched event or line carried, as only the consumer's parser
    can tell. The reader keeps the first-event budget armed until the consumer
    reports the first [Output] and arms the inter-token idle budget after it.
    A provider's opening frame is [Prelude]: Responses sends
    [response.created] and Anthropic sends [message_start] before prefill and
    before any reasoning, so a reader that switched budgets on the first data
    line put a silent prefill under the short inter-token bound. Pings,
    structural frames and anything else that carries no token are [Prelude]
    too; a text, thinking, tool-argument or media delta is [Output]. *)
type dispatched_event =
  | Prelude
  | Output

(** What the consumer wants after one dispatched event or line, and what that
    event was.

    [Stop] ends the read loop before its next blocking read. A consumer that
    has stopped consuming must return it: otherwise the socket keeps
    delivering a body nobody reads until the provider finishes or a deadline
    fires, and the caller pays for output it discards while the connection is
    held for the whole of it. The decision is returned rather than asked for
    through a predicate so no caller can omit it.

    Both readers return [unit], so a caller cannot tell a [Stop] exit from an
    end of body. That is only safe while [Stop] means the consumer has already
    failed the response: a consumer that stopped for a benign reason — a
    terminal marker it recognised, say — would hand its accumulator a body it
    truncated on purpose and finalize it as a complete answer. Stop because
    the answer is void, not because you have enough of it. *)
type stream_continuation =
  | Continue of dispatched_event
  | Stop

(** [max_event_bytes] bounds the JOINED payload of a single event, defaulting
    to the shared response-body limit. Per-line size is already bounded by the
    reader's own [max_size]; the multi-line join accumulates outside that
    bound, so without this a provider that never sends the blank dispatch
    boundary grows the accumulator without limit.

    The armed deadline is anchored, not per read. A first-event or body budget
    is anchored at the first body read and no line moves it; the idle budget
    is anchored at the last payload-bearing line. Comments,
    [id]/[retry]/unknown fields and bare delimiters never renew a budget, so a
    provider cannot hold the stream open by emitting one ignorable line per
    budget, and a prelude frame cannot hold a first-event budget open either.

    [on_bodiless_body], when supplied, runs once at end of body if no [data:]
    payload was dispatched at all: some providers and gateways answer a
    request the caller accepted as SSE with a bare JSON error object instead
    of an event stream. It receives the raw lines (LF-joined) so the caller
    can read a provider error envelope out of them; it never runs after a
    [Stop] exit (which always follows a dispatched payload), after an
    oversized event, or when retention passed [max_bodiless_body_bytes]
    (default 64 KiB) — a truncated body is not handed out. Omitting it keeps
    the previous behaviour exactly. *)

val read_sse
  :  ?clock:_ Eio.Time.clock
  -> ?idle_timeout:float
  -> ?first_event_timeout:float
  -> ?body_timeout:float
  -> ?max_event_bytes:int
  -> ?max_bodiless_body_bytes:int
  -> reader:Eio.Buf_read.t
  -> on_data:(event_type:string option -> string -> stream_continuation)
  -> ?on_bodiless_body:(string -> unit)
  -> unit
  -> unit

(** Read NDJSON-formatted lines from a reader (one JSON object per
    line). Blank lines are skipped so a trailing newline does not
    yield an empty payload. Returns normally on [End_of_file].

    When both [clock] and [idle_timeout] are supplied, raises
    [Eio.Time.Timeout] when [idle_timeout] seconds pass after the last
    non-blank line (after the first body read, before any), so this bounds
    inter-line idle, not total stream duration; a blank line does not renew
    it. Before the first [Output] a first-event or body budget governs
    instead when one is supplied (below). Supplying
    [idle_timeout] WITHOUT [clock] raises [Invalid_argument] (silent
    disarm removed). The raised timeout should be caught by the caller
    and surfaced as [TimeoutError { phase = Stream_idle state; _ }] so
    downstream policy can see which stream state stalled.

    Agent Core contract: [first_event_timeout], when supplied (with [clock]),
    bounds the wait for the first line the consumer reports as [Output] — the
    time-to-first-token (prefill) window — separately from [idle_timeout],
    which arms only after that first output for inter-token idle. A
    first-event budget from [first_event_timeout] or [body_timeout] is one
    window from the first body read to that [Output]: a blank line and a line
    reported as [Prelude] neither end it nor extend it. Omitting both falls
    back to [idle_timeout], which keeps its gap meaning; with none supplied
    the wait stays unarmed, as before this change. Inter-token idle still
    guards once the stream produces. Supplying [first_event_timeout] or
    [body_timeout] WITHOUT [clock] raises [Invalid_argument]. *)
val read_ndjson
  :  ?clock:_ Eio.Time.clock
  -> ?idle_timeout:float
  -> ?first_event_timeout:float
  -> ?body_timeout:float
  -> reader:Eio.Buf_read.t
  -> on_line:(string -> stream_continuation)
  -> unit
  -> unit
