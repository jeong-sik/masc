(** The pre-tool hook MASC gives a Codex client that carries a walk
    ([docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md] §4.3).

    Codex starts the hook before each tool call and writes what it is about
    to call on the hook's standard input. The hook asks the desk of the
    running MASC server ([Runtime_codex_walk_hook_desk]) over a Unix socket
    and ends with the status Codex reads: {!allowed_status} lets the call
    through, {!refused_status} refuses it. Whatever goes wrong refuses: input
    that cannot be read, a desk that cannot be reached, an answer that is not
    one of the two.

    The hook carries no secret. The socket sits in a directory only the
    server's user can enter, so reaching it is the proof. *)

(** One tool call Codex asks about. [session_id] is the id [thread/start]
    returned, and [tool_use_id] is the [callId] of the request MASC receives
    when the call is for one of its tools (RFC §3.3). *)
type question =
  { session_id : string
  ; tool_use_id : string
  ; tool_name : string
  }

type reply =
  | Allow
  | Deny

val question_of_text : string -> question option
(** Reads what Codex writes on the hook's standard input, and the line the
    hook sends to the desk: a JSON object holding the three as strings.
    Other fields are not read. [None] for anything else. *)

val question_to_line : question -> string
(** One line, without the line end. *)

val reply_of_text : string -> reply option
val reply_to_line : reply -> string

val command : program:string -> socket:string -> string
(** The command line given to Codex: [program] is the hook executable
    ([bin/masc_codex_walk_hook.ml]) and [socket] the desk's socket, both by
    absolute paths. Codex's trust hash covers this text, so it has to stay
    the same for as long as the desk lives. *)

val allowed_status : int
val refused_status : int

val ask : socket:string -> question -> (reply, string) result
(** Connects, sends the question as one line and reads the answer until the
    desk closes, blocking. *)

val run : socket:string -> int
(** The hook program: reads standard input, asks, and returns the exit
    status. A refusal writes its reason on standard error, where Codex reads
    it. *)
