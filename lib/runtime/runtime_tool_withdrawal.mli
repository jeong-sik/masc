(** Whether the client that asked for a tool call has taken the request back.

    A client with a time limit of its own stops waiting for an answer, says so or
    closes its connection, and may ask for the same thing again. So a call that is
    withdrawn before it is handled does not start, and one that runs ends its
    {!wait}s and does not go on to what they were for. Past its last {!wait} and
    {!start} a call goes on to its end, because its effect may already be under way.
    A line that knows neither, such as the one for a session on a remote box, lets a
    withdrawn call through. *)

type t
(** One call. *)

val create : unit -> t

val withdraw : t -> unit
(** The client no longer waits for the call. When the call is over, only what
    {!unless_withdrawn} holds back can change: the client may take the call back
    before its answer is written. *)

val is_withdrawn : t -> bool

val can_be_withdrawn : t -> bool
(** [false] once the call is withdrawn or over. *)

val during : t -> (unit -> 'a) -> 'a
(** Handles the call. A {!wait} in it, and in the fibers it forks, is a wait of
    this call. The call is over when the function ends. A fiber that lives on
    then has no client that could take anything back. *)

val wait : (unit -> 'a) -> 'a option
(** What a call waits for before it takes effect, such as the calls ahead of it
    or a judge. [None] as soon as the client withdraws the call: what ran is
    cancelled. Outside of {!during} the wait ends only with its own answer. *)

val withdrawn_when : (unit -> unit) -> (unit -> 'a) -> 'a
(** [withdrawn_when gone run] is [run ()]. The call that this fiber handles is
    withdrawn as soon as [gone ()] returns, for a transport that can tell that its
    client is gone. [gone] must not raise, and is cancelled when [run] ends. *)

val start : (unit -> 'a) -> 'a option
(** What a call does once it has waited in a line that {!wait} cannot leave.
    [None], and nothing runs, if the client withdrew the call by then. *)

val unless_withdrawn : (unit -> unit) -> unit -> unit
(** What follows the answer of the call that this fiber handles, such as the
    mark that its result was delivered. It does nothing when the client withdrew
    the call by then: that client drops the answer. *)
