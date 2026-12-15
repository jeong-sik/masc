(** Read-only Fusion run detail projected from the run registry and Board's
    exact typed-origin index. *)

type evidence_status = Fusion_run_projection.evidence_status =
  | Recorded
  | Pending
  | Absent

type evidence = Fusion_run_projection.evidence =
  { status : evidence_status
  ; post : Board.post option
  }

type detail = Fusion_run_projection.detail =
  { run : Fusion_run_registry.run
  ; evidence : evidence
  }

type lookup = Fusion_run_projection.lookup =
  | Found of detail
  | Run_absent  (** The registry holds no run of this id. *)
  | Run_hidden
      (** The registry holds the run, and the caller does not read its Keeper
          (RFC keeper-events-reach-their-readers D6). The detail answers it as
          an absent run without a Board reference. *)

val detail_prefix : string

val to_yojson : generated_at:string -> detail -> Yojson.Safe.t
(** Serialize the detail contract with explicit [evidence.post] JSON or null. *)

val list_response :
  reader:Masc_board_handlers.Board_access.reader ->
  reads_keeper:(string -> bool) ->
  generated_at:string -> registry:Fusion_run_registry.t -> Yojson.Safe.t
(** Shared HTTP/1 and HTTP/2 list payload. Startup replay diagnostics and
    historical Board references are separate from the retained run list;
    Board publication time is never used as a run completion timestamp. The
    run list holds only the runs whose Keeper [reads_keeper] admits (RFC
    keeper-events-reach-their-readers D6). *)

val detail_response :
  reader:Masc_board_handlers.Board_access.reader ->
  reads_keeper:(string -> bool) ->
  generated_at:string ->
  registry:Fusion_run_registry.t ->
  path:string ->
  [ `Bad_request | `Not_found | `OK ] * Yojson.Safe.t
(** Shared HTTP/1 and HTTP/2 detail response. The path suffix is decoded
    exactly; a blank suffix is [Bad_request] and an unknown run is
    [Not_found], with a historical Board reference when an exact origin exists.
    A run whose Keeper [reads_keeper] does not admit is answered as unknown,
    without a Board reference. *)
