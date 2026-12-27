(** The operator quiz Lane Add-on worker (add-on OCaml RFC #60623), an
    MCP server on stdio: [compose] opens a
    session, then the host asks what the worker waits for
    ([lane_host_requests]) and delivers each result ([lane_host_result]).
    The private operator port reads a single revision of the revealed rows.
    Every decision is in [masc.operator_quiz] and every fact in the log
    under the state directory. *)

module Manifest = Operator_quiz_worker_manifest
module Tools = Operator_quiz_worker_tools
module State = Operator_quiz_worker_state
module Reply = Operator_quiz_worker_reply

val call : State.t -> string -> Yojson.Safe.t option -> Mcp_protocol.Mcp_types.tool_result
(** One [tools/call] of the named tool, as the server answers it: the
    output as structured content with a short summary text, or an error
    result whose text is the refusal. A reply the host could not read
    within [max_reply_bytes] is replaced by an error result. An oversized
    reply does not establish whether the action has taken effect. *)

module Server (T : Mcp_protocol.Transport.S) : sig
  val run : State.t -> Manifest.t -> transport:T.t -> unit
  (** Serve the quiz tools over [transport] until it closes, as the MCP
      server [masc-addon-worker operator-quiz] runs over stdio. The frame
    uses the id on the wire, including its JSON escaping. If even an
    empty tool error cannot carry the id, close before dispatch.
    [tools/list]
      sends {!Tools.all}, and each [tools/call] is {!call}, with an
      exception of a handler answered as an error result. *)
end

type options

val usage : string

val options_of_args : string list -> (options, string) result
(** [--state-dir DIR], required; the manifest written into the worker is
    read here, so a worker without one does not start. *)

val run : options -> Eio_unix.Stdenv.base -> unit
(** Serve the quiz tools over stdio until the host closes it. *)
