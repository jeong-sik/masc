(** The Tools projection a source-owned server worker publishes, and the public
    activity window. Reads of the projection never compute or touch the
    filesystem. An epoch's publisher cannot replace a successor's value,
    including when both epochs use the same paths. *)

type tools_projection = private {
  base_path : string;
  workspace_path : string;
  masc_root : string;
  json : Yojson.Safe.t;
  etag : string;
  encoded : Http_response_payload.prepared;
}

type tools_result =
  | Tools_pending of Yojson.Safe.t
  | Tools_ready of Yojson.Safe.t
  | Tools_error of Yojson.Safe.t
(** Readiness from the actual tools reader, independent of empty inventories. *)

type publisher
type tools_update

val activate : config:Workspace.config -> is_current:(unit -> bool) -> publisher
(** Install an empty publisher for one captured workspace epoch. The original
    cheap, non-yielding scope predicate gates reads too: replacement already
    withdraws old values before the successor worker is scheduled. *)

val retire : publisher -> unit
(** Clear only this publisher; a successor keeps its current values. *)

val prepare_tools : publisher -> Yojson.Safe.t -> tools_update
(** Prepare JSON, ETag and encodings on a worker, retaining the exact publisher. *)
val publish_tools : tools_update -> unit
(** Install a successful immutable value. It does no encoding or I/O. A retired
    publisher can update only its own cell. *)

val tools : unit -> tools_projection option
(** What the current epoch's publisher holds. *)

val tools_for_config : Workspace.config -> tools_projection option
(** {!tools} when it was published for the exact base, workspace and MASC-root
    scope of this config, without filesystem resolution. *)

val public_activity_events : Workspace.config -> Yojson.Safe.t
(** Shared public events projection. Every hit revalidates its Public parent
    proof. Invoke on a worker. *)

val public_activity_events_cached_opt : Workspace.config -> Yojson.Safe.t option
(** Lock-free read of a fresh, proof-valid cached public events projection. *)

val invalidate_public_activity_events : base_path:string -> unit
(** Drop this workspace's retained public window before source publication. *)

val reset_for_test : unit -> unit

module For_testing : sig
  type activity_cache
  val make_activity_cache : unit -> activity_cache
  val refresh_activity_events :
    config:Workspace.config -> now:(unit -> float) -> ttl:float ->
    cache:activity_cache ->
    (keep:(Activity_graph.event -> bool) -> Yojson.Safe.t) -> Yojson.Safe.t
end
