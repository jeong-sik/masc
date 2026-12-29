(** Host retrieval when the current request cannot call or load the shared
    reader. No memory mutation or broad briefing substitution occurs.
    Honors the System One lane switch, credentials and Keeper exclusion. Model
    calls persist their request and response. Changed ledger/source evidence
    prevents publishing that selection; failures remain explicit. *)

type prepared

type delivered_fact =
  { fact_id : string
  ; revision : int
  ; updated_seq : int
  ; claim : string
  ; selection_use : Keeper_workspace_memory_selection.use option
    (** The decision made after source inspection. Earlier captures may lack it. *)
  }

type rendered = { text : string; world_facts : delivered_fact list }

val prepare : config:Workspace.config -> keeper_id:string -> purpose:Yojson.Safe.t -> prepared
(** Offers what the turn of [keeper_id] may read of shared memory
    ({!Keeper_access.reads_in_turn_of}), as when it asks the reader itself. The
    rest is neither named nor counted. With selection switched off or a
    Keeper excluded, no candidate store is read and no section is added. *)

val render_prepared_with_evidence : prepared -> rendered
(** Revalidate selected source records before reusing the prepared projection.
    A change detected before publishing returns an explicit message without
    selected records. [world_facts] carries the public MVCC fact versions
    rendered into that projection, in selection order and after any capacity
    reduction. An unavailable or payload-free render has no fact evidence.
    This does not bind the result to later dispatch.

    A [Sys_error] while the prompt registry renders this
    projection returns the existing unknown-availability message and logs the
    I/O detail. Other exceptions, including cancellation, propagate. This
    rendering boundary does not change source validation, retention or the
    proposed-projection receipt into evidence of dispatch. *)

val render_prepared : prepared -> string
val defer_for_capacity : prepared -> Keeper_memory_delivery_reprojection.t
(** Called only after a runtime authorizes an effect-safe retry for an explicit
    input capacity refusal. Persist and remove whole selected records only when
    the rendered projection becomes strictly smaller. Never rerun selection.
    If the observed projection is no longer current at commit, return an error
    and do not overwrite it; an already retained proposal may remain in the
    journal. *)

module For_testing : sig
  val prepare_projection : payload:Yojson.Safe.t ->
    validate:(Yojson.Safe.t -> (unit,string) result) ->
    retain:(reason:string -> payload:Yojson.Safe.t -> (unit,string) result) -> prepared
  val collect_with_snapshots :
    summary:(unit -> (Yojson.Safe.t,string) result) ->
    detail_snapshot:(unit -> id:string -> (Yojson.Safe.t,string) result) ->
    evaluate:Keeper_workspace_memory_selection.evaluate ->
    purpose:Yojson.Safe.t -> (Yojson.Safe.t,string) result
  val collect :
    ?is_excluded:(string -> bool) ->
    summary:(unit -> (Yojson.Safe.t,string) result) ->
    detail:(id:string -> (Yojson.Safe.t,string) result) ->
    evaluate:Keeper_workspace_memory_selection.evaluate ->
    purpose:Yojson.Safe.t -> unit -> (Yojson.Safe.t,string) result
  val collect_from_store :
    reads_keeper:(string -> bool) ->
    base_path:string ->
    is_excluded:(string -> bool) ->
    evaluate:Keeper_workspace_memory_selection.evaluate ->
    purpose:Yojson.Safe.t -> (Yojson.Safe.t, string) result
  val prepare_from_store :
    reads_keeper:(string -> bool) ->
    base_path:string ->
    is_excluded:(string -> bool) ->
    evaluate:Keeper_workspace_memory_selection.evaluate ->
    purpose:Yojson.Safe.t ->
    validate:(Yojson.Safe.t -> (unit, string) result) ->
    retain:(reason:string -> payload:Yojson.Safe.t -> (unit, string) result) ->
    (prepared, string) result
end
