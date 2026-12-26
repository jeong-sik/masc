(** Where spans begin and end around an agent run, its model calls, its tools
    and its hooks.

    agent_core only marks the spans. The host decides what becomes of them: it
    puts a {!t} in the agent's options, and {!null} records nothing. *)

(** {1 Spans} *)

type span_kind =
  | Agent_run
  | Api_call
  | Tool_exec
  | Hook_invoke

val span_kind_to_string : span_kind -> string

type span =
  { kind : span_kind
  ; name : string
  ; agent_name : string
  ; turn : int
  }

(** {1 Tracers} *)

module type TRACER = sig
  (** Run the body once, inside a span, and return its result. A span opened
      while the body runs is a child of this one. The body's exception ends
      the span as failed and is raised again. {!Tracing.with_span} guards
      the operation against a tracer that breaks this. *)
  val with_span : span -> (unit -> 'a) -> 'a

  (** Headers that carry the current span to another service, or [[]] outside
      any span. *)
  val trace_context_headers : unit -> (string * string) list
end

type t = (module TRACER)

(** Records nothing. *)
val null : t

(** The headers of the current span, or [[]] when the tracer fails to give
    them. Reserved runtime exceptions still propagate. *)
val trace_context_headers : t -> (string * string) list

(** Run [f] inside a span and keep its result, or its exception and backtrace,
    when the tracer fails. A tracer failure before [f] is entered runs [f]
    without a span; a failure after entry never runs [f] again. Reserved
    runtime exceptions from the tracer still propagate. *)
val with_span : t -> span -> (unit -> 'a) -> 'a
