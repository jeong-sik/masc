(** The daemon fiber of a Hive layer (RFC the-registry-knows-who-reads-each-field
    §3.2 and §3.4). When the fiber dies by an exception while the server goes
    on, the layer's status read says so and from when, instead of keeping the
    last mode it showed. Layer 1, the schema publish, and layer 3, the usage
    report, both run in one. *)

type ended =
  { at : float  (** Unix seconds *)
  ; error : string  (** the exception, as [Printexc.to_string] prints it *)
  }

val run : now:(unit -> float) -> on_end:(ended -> unit) -> (unit -> unit) -> unit
(** [run ~now ~on_end body] runs [body]. If [body] raises, [on_end] gets the
    time and the exception, and [run] returns: the fiber ends and the server
    goes on. A cancellation is the server's switch ending; it goes on as it
    came and [on_end] is not called. A [body] that returns leaves the layer's
    last status as its final one. *)
