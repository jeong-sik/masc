(** Protocol codec for the Phase 1 SSH remote execution lane.

    Single source of truth (SSOT) shared by the keeper-side SSH runner
    (encodes requests, parses trailers/probes) and the remote
    [masc-exec-shim] binary (parses requests, emits trailers/probes).
    Pure OCaml, no I/O — the module only transforms strings, so both
    sides can never drift on the wire format. *)

(** {1 Error codes}

    Every [Error] string returned by this module starts with one of
    these snake_case codes, followed by [": "] and a human-readable
    detail.  Callers (Tasks 5/6) match on the code prefix:

    - ["remote_ssh_transport_error"] — malformed framing, unterminated
      JSON, base64 failure, length-prefix mismatch, [stdin_len]
      mismatch, absent or malformed trailer, trailer invariant
      violation.  A transport error means the peer's bytes could not be
      trusted; the caller MUST surface it as a transport failure and
      MUST NOT fabricate an exit code (never "exit 0").

    - ["remote_ssh_version_error"] — a request frame or trailer whose
      [v] field is no {!major} this build speaks, or a v2 frame that carries
      a [mode]. *)

(** {1 Protocol major}

    The shim and the server are deployed separately, so one release apart
    they still have to talk. Every major this build reads and writes is a
    constructor here: v2 is v3 without [mode] and means [Effect]. The newer
    side reads the other's probe ({!major_of_probe}) and frames requests in
    that major; a trailer echoes its request's. Closed: an integer that is
    no constructor is a version error, never a guess. Retiring v2 is
    deleting [V2]; the compiler then points at every arm that spoke it. *)
type major =
  | V2
  | V3

val newest : major
(** [V3]: what this build speaks when nothing has told it otherwise. *)

val majors : major list
(** [[V2; V3]], every constructor, for prose that lists them. *)

val int_of_major : major -> int
(** The [v] on the wire: [V2] → [2], [V3] → [3]. *)

val major_of_int : int -> major option
(** [None] for an integer this build does not speak. *)

val protocol_version : int
(** [int_of_major newest = 3]: the shim's own version major and the number
    the operator-facing skew messages name. v3 added [mode]. *)

(** {1 Execution mode}

    How the shim boxes the payload. [Effect] runs in an allowlist box
    (Landlock): the request root, /tmp and the endpoint's granted roots are
    writable, the system read roots are read-only, and sockets are left alone.
    [Observe] denies filesystem writes outside the shim's per-run scratch
    directory and verified /dev/null discard device (Landlock), and every
    [socket(2)] (seccomp). [Guest_local] denies only sockets: writes stay
    inside the box the payload runs in. [Terminal] is the [Effect] box with the
    host's devices open, for a person's shell on a PTY. A Keeper's command never
    asks for it: with the devices it could read that person's terminal. Every box is applied by the shim to
    itself before exec, unprivileged under no_new_privs; a shim on a kernel
    that cannot build one refuses it with [shim_error =
    "observe_unsupported: ..."] or [shim_error = "effect_box_unsupported:
    ..."] rather than running unboxed.
    The closed set on the wire is ["effect" | "observe" | "guest_local" |
    "terminal"]. *)
type mode =
  | Effect
  | Observe
  | Guest_local
  | Terminal

val mode_to_string : mode -> string
val mode_of_string : string -> mode option

val observe_capability : string
(** The probe capability a shim advertises when it can run [Observe] and
    [Guest_local] here: ["observe"]. *)

val effect_box_capability : string
(** The probe capability a shim advertises when it can box [Effect] here:
    ["effect_box"], exactly when the kernel's Landlock ABI is 3 or later. Kept
    apart from {!observe_capability}: the Effect box needs no seccomp. *)

val user_notif_capability : string
(** The probe capability a shim advertises when this kernel accepts
    [SECCOMP_FILTER_FLAG_NEW_LISTENER] ({!Exec_shim.user_notif_supported}):
    ["user_notif"]. On such a host an [Observe] run records the socket calls
    its box refused in the trailer's [observed_syscalls]; on any other host
    the box refuses them without a record. *)

val request_acceptance_capability : string
(** The probe capability a shim advertises when it answers a request that
    sets [acceptance_frame]: ["request_acceptance_frame"]. The host reads an
    absent frame as evidence only from a shim that advertises this. *)

val live_paths_env_name : string
(** [MASC_LIVE_PATHS]: where a request that set [live_paths] finds the answer,
    as JSON: [{"paths": ["/abs", ...]}], or [{"unreadable": "<why>"}] when a
    process could not be read. *)

val github_token_env_names : string list
(** The environment names a GitHub token rides in: [GH_TOKEN], [GITHUB_TOKEN],
    [GH_ENTERPRISE_TOKEN], [GITHUB_ENTERPRISE_TOKEN]. The server strips them
    from what a keeper's commands inherit so each keeper acts as its own
    GitHub identity ([GH_CONFIG_DIR]); the shim refuses them in an endpoint's
    [env_file] for the same reason. *)

val keeper_git_author_env_names : string list
(** [GIT_AUTHOR_NAME] and [GIT_COMMITTER_NAME]: the names the runtime sets
    to the Keeper's name in every environment a Keeper command runs in, so
    each commit a Keeper makes names that Keeper. The value is the runtime's,
    not the Keeper's: the shim refuses these names in an endpoint's
    [env_file], and the lane's copy replaces a caller-supplied one. Emails
    are left to whatever git config the command sees. *)

val keeper_git_author_env : keeper_name:string -> (string * string) list
(** {!keeper_git_author_env_names}, each paired with [keeper_name]. *)

val denylisted_env_name : string -> bool
(** [true] for names never accepted from the wire: [PATH], [HOME],
    [LD_PRELOAD], [LD_LIBRARY_PATH], [BASH_ENV], [ENV], and every name
    with the [DYLD_] prefix.  Matching is case-sensitive; [PATH] from the
    wire is dropped even when it appears in the endpoint allowlist.  The
    shim applies this test to the environment it receives and is the
    authority; the host applies the same test, so these names do not cross
    the wire at all. *)

val default_scratch_root : string
(** [/tmp]: where a shim makes a boxed request's scratch when its config
    names no [scratch_root]. Shared with the microvm boot, which mounts the
    guest's in-memory filesystem here, so the host never has to write the
    key into a config a shim one release behind would refuse as unknown. *)

val effect_shared_tmp : string
(** [/tmp]: the one folder besides the request root that an Effect box opens
    for writing without any configuration. The shim grants it, and the host
    identifies paths there when an OpenSSH endpoint opens it through
    [allowed_paths]. *)

(** {1 Request frame} *)

type stdin =
  | Framed of int64
      (** Exactly this many bytes follow the JSON inside the initial frame.
          Child stdin closes after those bytes are delivered. *)
  | Interactive
      (** No bytes follow the JSON inside the initial frame. Subsequent channel
          bytes are the child's stdin, unchanged. Channel EOF cancels the
          execution; it is not a graceful half-close of the child's input. *)

type request =
  { v : major
    (** a request is framed in the receiving shim's major; a trailer echoes
        its request's *)
  ; argv : string list  (** remote argv; each entry base64 on the wire *)
  ; env : (string * string) list
    (** environment overlay; names and values base64 on the wire *)
  ; cwd : string  (** remote working directory; base64 on the wire *)
  ; remote_root : string
    (** the jail this one call runs inside; base64 on the wire.

        The shim's own config states the widest root that host will ever
        allow, and this narrows it for this request. It is carried rather
        than read from the shim's config because one host runs endpoints for
        several Keepers, each with its own root, and a single global value
        makes every root but one read as an escape. Required, not optional:
        an absent jail has no safe reading, and the protocol version is
        matched exactly so there is no older client to keep working. *)
  ; timeout_sec : float
    (** payload wall-clock budget, enforced server-side by the shim *)
  ; stdin : stdin
  ; mode : mode  (** how the shim boxes the payload; ["mode"] on the wire *)
  ; acceptance_frame : bool
    (** ask the shim to write {!render_acceptance_frame} to the front of its
        stderr once it has accepted this request. Sent only to a shim whose
        probe lists {!request_acceptance_capability}; absent on the wire
        when [false], so every request an older host sends reads as [false].
        Refused for a v2 frame, whose shim cannot answer it. *)
  ; live_paths : bool
    (** ask the shim to tell the payload, in {!live_paths_env_name}, which
        paths below [remote_root] live processes use. Absent on the wire when
        [false]. A shim that does not know the field leaves the variable out,
        so the payload has to read a missing variable as "not known". *)
  }

(** Wire layout (§4.2):

    {v
    [0        8              8+json_len            8+json_len+stdin_len]
    [ 8-byte  ][ request JSON ][        raw stdin bytes               ]
    [ BE  L   ]
    v}

    The 8-byte big-endian length L covers BOTH the request JSON and the
    raw stdin bytes: [L = json_len + stdin_len].  (The spec's
    "[len][JSON][stdin_len raw bytes]" layout; this file is the
    contract, and {!decode_request} agrees.)

    The request JSON is a compact object:
    {[
      { "v": 3,
        "argv": ["<base64>", "..."],
        "env": [["<base64 name>", "<base64 value>"]],
        "cwd": "<base64>",
        "remote_root": "<base64>",
        "timeout_sec": 300.0,
        "stdin_len": 0,
        "mode": "effect" }
    ]}

    [Interactive] is V3-only. Its JSON contains ["stdin_stream": true] and
    omits [stdin_len]; its length prefix covers only JSON. A peer that knows
    only framed input requires [stdin_len] and rejects this header before
    spawning, even if an earlier capability observation is stale. Exactly one
    input representation is allowed, including no duplicate input keys.
    Live bytes after this complete header are not part of [decode_request].

    Binary-suspect fields ([argv] entries, [env] names and values,
    [cwd]) are base64-encoded (RFC 4648, standard alphabet, WITH
    padding) INSIDE the JSON, so invalid UTF-8 and control bytes
    round-trip losslessly.  [stdin] is NOT base64: it travels as raw
    bytes after the JSON, delimited by the length prefix. *)

val encode_request : request -> stdin:string -> (string, string) result
(** [encode_request req ~stdin] renders one complete frame
    (length prefix + JSON + raw stdin).

    Fails with [remote_ssh_transport_error] when:
    - [req.timeout_sec] is not finite ([nan]/[infinity] do not survive
      JSON — caught here instead of raising);
    - [Framed length] differs from the byte length of [stdin], or
      [Interactive] is given a nonempty initial payload.
    Interactive input in V2 is a version error. *)

val decode_request : string -> (request * string, string) result
(** [decode_request frame] parses exactly one frame: [frame] must be
    precisely [8 + L] bytes (trailing bytes are an error).  Returns the
    decoded {!request} and the raw stdin payload.

    Errors:
    - shorter than the 8-byte prefix, length-prefix mismatch,
      unterminated or invalid JSON, bad base64, missing/mistyped
      fields, negative [stdin_len], or declared [stdin_len] not equal
      to the number of bytes actually present after the JSON →
      [remote_ssh_transport_error];
    - non-finite [timeout_sec] on the wire (e.g. [1e999], [nan]) →
      [remote_ssh_transport_error] — a timer must never receive
      [infinity];
    - a [mode] outside the closed set → [remote_ssh_transport_error];
    - an unsupported major, or interactive input in V2 →
      [remote_ssh_version_error].

    The [stdin_len] check happens BEFORE the payload is handed back, so
    a truncated frame can never be mistaken for a valid request.

    Duplicate input keys and ambiguous input representations are rejected.
    Other duplicate JSON keys retain their existing first-wins behavior. *)

(** {1 Result trailer}

    The shim appends the result trailer after the payload's stderr,
    delimited by [\x1e] (RS, a control byte that cannot appear in valid
    UTF-8):

    {v
    \x1e{"masc_exec_result":{"v":3,"exit":0,"signal":null,
                             "timed_out":false,"shim_error":null}}\x1e
    v}

    This is how WEXITED vs WSIGNALED vs shim/transport errors stay
    distinct (ssh alone exits 255 for its own errors). *)

type trailer =
  { v : major
    (** a request is framed in the receiving shim's major; a trailer echoes
        its request's *)
  ; exit : int option  (** set iff the payload exited normally *)
  ; signal : int option  (** set iff the payload died on a signal *)
  ; timed_out : bool  (** true iff the shim killed the payload on
                          [timeout_sec] *)
  ; shim_error : string option  (** a shim-level failure, including setup
                                    refusal before payload execution or
                                    incomplete output delivery after it *)
  ; observed_syscalls : int list
    (** syscall numbers the supervisor's user_notif drain recorded and
        denied during an [Observe]-mode run, oldest first; [[]] outside
        Observe mode or when nothing was attempted. This is evidence
        about what the payload tried, kept as its own typed field
        distinct from the exit/signal/shim_error acknowledgement of how
        the run itself ended — not a hint folded into those fields or a
        side-channel text line. Absent on the wire (older peers, or a
        run with nothing observed) decodes to [[]]. *)
  }

type execution_boundary =
  | Sandbox_applied
  | Setup_failed
  | Exec_failed
  | Child_ack_unavailable
  | Refused
  | Refused_socket
  | Refused_write
(** [Sandbox_applied] acknowledges that the child finished its sandbox setup.
    It does not prove exec succeeded or that the command achieved its goal.
    [Exec_failed] means setup succeeded but exec itself reported an error.
    [Refused_socket] and [Refused_write] are the two box rules that can
    refuse setup itself, typed by the child's own acknowledgement of which
    rule failed (the socket filter, the Landlock ruleset) -- the child knows
    this from its own syscall results, never from anything the payload
    printed. Plain [Refused] keeps meaning a refusal the child did not
    attribute to one rule, including every older shim. *)

type execution_receipt = { mode : mode; boundary : execution_boundary }
(** The mode/plan is reported by the shim. Only [Sandbox_applied] and
    [Exec_failed] acknowledge successful sandbox setup; a refusal, setup
    failure, or absent child acknowledgement does not. *)

val execution_receipt_to_yojson : execution_receipt -> Yojson.Safe.t
val parse_execution_receipt : string -> (execution_receipt option, string) result
(** Read optional evidence from the same result trailer. Missing evidence is
    [Ok None]; malformed evidence is [Error], never inferred from requested
    mode, stderr text, or the payload exit code. As with [parse_trailer], the
    transport status must agree before the response is authoritative. *)

val render_trailer : ?execution_receipt:execution_receipt -> trailer -> string
(** [render_trailer t] is the exact [\x1e]-delimited byte string the
    shim appends to stderr.  Control bytes inside [shim_error] are
    JSON-escaped by the renderer, so no literal [\x1e] can appear
    between the delimiters. *)

(** {1 Request acceptance frame}

    The shim writes this to the front of its stderr, once, after it has read
    and checked a request that set [acceptance_frame] and before the payload
    can write. It says only that this request reached the shim and was
    accepted. It says nothing about the outcome, which stays in the trailer. *)

val render_acceptance_frame : major -> string
(** [\x1e{"masc_request_accepted":{"v":N}}\x1e], echoing the request's major. *)

type acceptance_head =
  | Head_pending
    (** these bytes could still become a frame; hold them *)
  | Head_payload
    (** these bytes are not a frame and are payload from the first byte *)
  | Head_frame of { v : major; preamble : string; rest : string }
    (** a frame was read. [preamble] is what the transport itself wrote before
        the shim ran, [rest] what followed the frame; the caller sees
        [preamble ^ rest] *)

val acceptance_frame_max_bytes : int
(** A frame must start before this byte. A head with no record separator by
    then, or whose first one comes later, is payload. *)

val split_acceptance_head : string -> acceptance_head
(** Reads the front of a stderr stream. The frame is the first record
    separator in it: the transport may print a line of its own ahead of the
    shim, but the child cannot, because the shim writes the frame before the
    child runs. A frame is exactly the bytes {!render_acceptance_frame}
    writes for a major this build speaks; anything else that follows the first
    separator is payload. The answer for a head depends on the head alone, so
    reading a stream piece by piece, holding bytes while this is
    {!Head_pending}, ends in the answer for the whole stream. Total: a head
    that is no frame is [Head_payload] and is released unchanged. *)

val settle_acceptance_head : string -> string
(** The bytes to release when the stream ends while the head is still
    {!Head_pending}: all of it, except a trailing prefix of a frame, which
    is what a wire cut off mid-frame leaves and is not payload. *)

val parse_trailer : string -> (trailer, string) result
(** [parse_trailer tail] extracts the trailer from the TAIL of a
    captured stderr stream.

    Last-match semantics: the payload may itself have emitted
    [\x1e]-delimited junk earlier in the stream (stderr is not
    guaranteed UTF-8), so ONLY the final [\x1e ... \x1e] pair in [tail]
    is considered; earlier pairs are never inspected, so an earlier
    malformed pair cannot poison a well-formed final trailer.

    Honest limit of that rule: a transport error is produced only when
    the surviving final pair is absent or malformed.  If the real
    trailer was cut by tail truncation and an EARLIER well-formed pair
    survives (e.g. the payload itself printed a forged
    ["masc_exec_result"] blob), that earlier pair is indistinguishable
    from a real trailer by construction and WILL be accepted.  Hence:

    CONTRACT NOTE — {!parse_trailer} output is authoritative ONLY when
    the ssh channel closed cleanly (full EOF on both streams observed).
    On any ssh-level failure (client exit 255 or channel reset) the runner
    MUST classify the outcome as
    [remote_ssh_transport_error] itself, regardless of any trailer it
    managed to parse from the partial tail.

    Errors (all [remote_ssh_transport_error], or
    [remote_ssh_version_error] for [v <> 1]):
    - fewer than two [\x1e] bytes in [tail] (absent trailer);
    - the final pair is not valid JSON, lacks the ["masc_exec_result"]
      wrapper, or has missing/mistyped fields;
    - invariant violation: [exit], [signal] and [shim_error] are
      mutually exclusive (more than one set → malformed), and at least
      one of the three must be set unless [timed_out] is true (a
      trailer with no result information at all → malformed).

    Absent/malformed is NEVER mapped to a fabricated [exit 0]. *)

(** {1 Shim probe}

    [masc-exec-shim --probe] answers a plain JSON object
    [{"name":..., "version":..., "capabilities":[...]}].  The caller reads
    the shim's major with {!major_of_probe}: a spoken major is the version
    every request to that shim is framed in; one this build does not speak
    is the spec-level named error [remote_shim_version_skew] (fabricated by
    the caller — this module only supplies the reading). *)

type probe =
  { name : string  (** e.g. ["masc-exec-shim"] *)
  ; version : string  (** dotted semver, e.g. ["1.4.2"] *)
  ; capabilities : string list
  ; release : string option
      (** The MASC release the shim was built from, for example
          [Some "0.33.0"]. [None] from a shim built before this field
          existed, which is itself a skew signal. Unknown keys are ignored
          on the way in and an absent key is [None], so a v3 shim and a v3
          server disagree about this field without either refusing the
          other. *)
  ; source_identity : Source_identity.t option
      (** The source the shim was built from, as it names itself. Two builds of
          one release can come from different sources, so this and not [release]
          says whether the shim is this server's own. [None] from a shim built
          before this field existed, or by a build that knew no source. *)
  ; boot_id : string option
      (** Canonical kernel boot UUID when the shim can read one. This names a
          kernel boot, not a physical host or a durable workspace. An old shim
          or a platform without this observation returns [None]. *)
  }

val render_probe : probe -> string
val parse_probe : string -> (probe, string) result
(** [parse_probe] fails with [remote_ssh_transport_error] on invalid
    JSON or missing/mistyped fields. *)

val shim_config_env_var : string
(** [= "MASC_EXEC_SHIM_CONFIG"]. The one environment entry the shim reads for
    itself: where its config file is, when not at the default
    [/etc/masc-exec-shim.conf]. A transport that cannot write [/etc] on the
    endpoint (an Apple [container] guest with a read-only root) sets it on the
    shim's own process; it is never part of the payload environment. *)

val major_of_probe : probe -> (major, string) result
(** The major this build will frame requests to the probed shim in: [Ok V2]
    for ["2.4.1"], [Ok V3] for ["3.0.0"]; [Error] naming both sides for a
    major this build does not speak or a version with no numeric major.
    Never raises. *)

val interactive_stdin_capability : string
(** ["interactive_stdin"]. A host must observe this capability before sending
    an interactive header; a failed probe never grants it. *)

val supports_interactive_stdin : probe -> bool
(** Only a decoded V3 probe advertising {!interactive_stdin_capability}. *)

(** {1 Guest agent relay}

    The connection between masc and a microVM guest agent over a published
    Unix socket or a connected Firecracker vsock stream.
    One connection carries one request. masc writes a {!Relay.request_kind}
    byte and then, for a run, an ordinary request frame ({!encode_request}).
    The agent answers with chunks: a [Hello] first, then the shim child's
    stdout and stderr bytes as they arrive, then one [Exit] or [Unsaved].

    A chunk is a kind byte, a 4-byte big-endian payload length, and the
    payload. *)
module Relay : sig
  val version : int
  (** Version 2 adds the interactive request kind and its cancellation
      contract. The host admits an agent by its source identity, not by this
      number; the hello carries it so a refusal can say what the agent
      speaks. *)

  val serve_flag : string
  (** The shim argument that makes it the agent:
      [masc-exec-shim --serve SOCKET UID:GID]. *)

  val serve_vsock_flag : string
  (** [masc-exec-shim --serve-vsock UID:GID] in a Firecracker guest. *)

  val vsock_port : int
  (** The guest's reserved port. Binding it on Linux requires
      [CAP_NET_BIND_SERVICE], which the agent drops before serving. *)

  val policy_port : int
  (** The guest's loopback TCP port for its egress proxy, and the host vsock
      port a Firecracker guest reaches that proxy through. *)

  val policy_socket_path : string
  (** Where an Apple guest finds the host socket of its egress proxy. *)

  type request_kind =
    | Run  (** a finite request frame follows; queued input precedes EOF *)
    | Probe  (** the agent answers with the shim's [--probe] output *)
    | Interactive_run
        (** ['I']: a V3 interactive frame with empty initial payload follows,
            then raw input. Send-half-close cancels immediately, discarding
            queued input while leaving output delivery open. *)
    | Vsock_interactive_run
        (** ['V']: the same V3 frame and subsequent input, carried in
            blocks with a big-endian unsigned 16-bit byte count. A zero
            count cancels stdin while the relay still owes output and Exit.
            Firecracker maps a host half-close to a full vsock shutdown. *)
    | Save
        (** ['S']: the agent saves the Keeper's work disk and answers with
            [Exit (Exited 0)] or [Unsaved]. The launcher sends it before it
            ends a Firecracker VM. *)

  val request_kind_byte : request_kind -> char
  val request_kind_of_byte : char -> request_kind option

  val input_block_header_bytes : int
  val input_block_max_bytes : int
  (** Wire limits of one input block: a big-endian unsigned 16-bit byte count,
      then that many bytes. A zero count ends the input. It carries the input
      of {!Vsock_interactive_run} and what an Apple guest sends to its egress
      proxy: neither connection keeps the reply after a send-half-close. *)

  type exit_status =
    | Exited of int
    | Signaled of int  (** the guest OS signal number, as in the trailer *)

  type hello =
    { relay_version : int
    ; source_identity : Source_identity.t option
      (** the source the agent's shim was built from; [None] when its hello
          names none (a shim built before identities, or by a build that
          knew none). The host runs only an agent whose identity equals its
          own (RFC host-and-shim-share-one-build-identity). *)
    ; root_read_only : bool
      (** the guest root is mounted read-only *)
    ; uid : int  (** the uid the agent runs as once it has dropped root *)
    ; gid : int
    ; no_new_privs : bool
    }

  type chunk =
    | Hello of hello
    | Stdout of string
    | Stderr of string
    | Exit of exit_status
    | Unsaved of string
        (** Ends the stream in place of [Exit]: the work disk could not be
            opened or saved, for the reason given. What a command wrote may
            be lost. *)

  val max_payload_bytes : int
  (** The largest payload one chunk carries; [decode] refuses a longer one.
      [encode] splits longer [Stdout] and [Stderr] bytes into several
      chunks. *)

  val encode : chunk -> string
  (** One or more complete chunks for [chunk], concatenated. *)

  type decode_error =
    | Unknown_kind of int  (** the kind byte *)
    | Oversized of { length : int }
    | Malformed_hello of string
    | Malformed_exit of string

  type decoded =
    | Need_more  (** the chunk at [pos] is not complete yet *)
    | Chunk of { chunk : chunk; consumed : int }
        (** [consumed] bytes from [pos] made up [chunk] *)

  val decode : string -> pos:int -> (decoded, decode_error) result
  (** Reads the chunk that starts at [pos]. An unknown kind byte or an
      oversized length is an error as soon as the 5-byte header is in
      [buffer], before the payload arrives. Never raises. *)
end
