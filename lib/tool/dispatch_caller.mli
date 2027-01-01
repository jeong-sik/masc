(** The Keeper and turn context for the tool call a dispatch observer sees.

    A dispatch observer receives only the outcome and the result. The Keeper
    name, originating {!Ids.Turn_ref.t}, and {!Causal_origin.t} are not in
    either, so a caller that knows them binds them for the span of the call
    and observers read them back. Bindings live in the calling fiber and in
    every fiber forked inside it.

    A call made outside any binding has no Keeper or turn context. Accessors
    then return [None], and callers keep that as "not observed" instead of
    inventing a value. *)

(** [with_keeper name f] runs [f ()] with [name] as the calling Keeper. *)
val with_keeper : string -> (unit -> 'a) -> 'a

(** [with_keeper_turn ~keeper ?turn_ref ?causal_origin f] runs [f ()] with the
    calling Keeper and optional outbound turn lineage bound on the fiber.
    Omitting [turn_ref] or [causal_origin] masks any outer binding rather than
    borrowing an enclosing caller's turn. *)
val with_keeper_turn :
  keeper:string ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?causal_origin:Causal_origin.t ->
  (unit -> 'a) ->
  'a

(** [without_turn f] runs [f ()] with all Keeper and turn-lineage fiber
    bindings masked to [None], preventing background daemons, queue drainers,
    and stored-row retries from inheriting an enclosing turn's bindings. *)
val without_turn : (unit -> 'a) -> 'a

(** [current_keeper ()] is the Keeper bound by the nearest enclosing
    {!with_keeper} or {!with_keeper_turn}, or [None] when unbound or outside
    an Eio fiber. *)
val current_keeper : unit -> string option

(** [current_turn_ref ()] is the {!Ids.Turn_ref.t} bound by the nearest
    enclosing {!with_keeper_turn}, or [None] when unbound or outside an Eio
    fiber. *)
val current_turn_ref : unit -> Ids.Turn_ref.t option

(** [current_causal_origin ()] is the {!Causal_origin.t} bound by the nearest
    enclosing {!with_keeper_turn}, or [None] when unbound or outside an Eio
    fiber. *)
val current_causal_origin : unit -> Causal_origin.t option
