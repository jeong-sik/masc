(** Span identifiers, and running a body inside a span.

    A span needs a random identifier. When the operating system gives none,
    the span is lost and the body still runs. *)

exception Entropy_unavailable of string

val id_of_sample : kind:string -> (string, string) result -> string
(** The identifier in a sample of the entropy source. A failed sample and an
    all-zero one raise {!Entropy_unavailable}. *)

val trace_id : unit -> string
val span_id : unit -> string

val run
  :  start_span:(unit -> 'span)
  -> end_span:('span -> ok:bool -> unit)
  -> on_entropy_unavailable:(string -> unit)
  -> (unit -> 'a)
  -> 'a
(** Runs the body between [start_span] and [end_span]. The span ends with
    [ok:false] when the body raises, and the exception goes on. When
    [start_span] raises {!Entropy_unavailable}, the body runs without a
    span. *)
