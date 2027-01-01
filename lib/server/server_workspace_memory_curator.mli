(** One serialized in-process Workspace Memory Curator owner per physical
    workspace.

    Drains pending Keeper ordinary and source-bound facts through its own
    lane, [Standalone_lane.Workspace_memory_curator], via
    {!Agent_core.Exact_output.execute_flow_once} (with declared CLI
    fallback). When other Keepers have current sources outside the batch,
    the same lane first proposes search terms. Both steps use the current
    operator read scope, including group membership. An unavailable search
    plan still permits a disclosed original-only lookup. The owner retrieves actual
    sources before classification. A commit to a participating store
    withdraws its pending answer unless the ordinary writer confirms
    uninterrupted retention of the subjects, retrieved sources and
    dependencies of the quoted history and conflicts. The queued pass always
    collects current sources again. Only classification writes two-phase
    {!Workspace_memory_log} commits, updates
    {!Workspace_memory_ledger}, folds the World Memory facts the ledger now
    puts in one claim ({!World_memory.fold_shared_claims}), and notifies
    subscribed MCP clients via
    {!Mcp_server_eio_resource.notify_world_memory_updated}. *)

val start : sw:Eio.Switch.t -> config:Workspace.config -> unit
(** Start one serialized daemon owner for the resolved physical workspace
    under [sw] and subscribe to Keeper memory commits, changes to who can
    read a Keeper, and registry updates of its own lane. A changed input
    withdraws a superseded request from the wait for a provider slot.
    An already started visit still finishes and goes through admission.
    The daemon recovers incomplete
    {!Workspace_memory_log} batches before draining its first wake.
    A lane without a table follows the default order, and asks no model in a
    file whose default is none; declaring the Librarian's Memory lane does not
    start it. No-op when an owner for that physical workspace already runs. *)

val retry_pending_observations : base_path:string -> unit
(** The maintenance tick. Wake an existing owner, as a tick, only when its
    prior pass left something for the tick: a classification that waits for a
    slot that said nothing ([Lane_silent]), a registry replacement in
    progress, a store that could not be read, or a failure of masc's own. A
    tick pass asks the waiting facts again with the new ones. Shutdown owners
    stay stopped. *)

type refresh = Workspace_memory_refresh.t = Queued | No_owner | Unavailable of string

val request : base_path:string -> refresh
(** Resolve the physical workspace off-domain and queue one drain cycle on its
    existing owner without running model or storage work in the caller. The
    classification memory starts over in a new generation: the facts set
    aside are asked again. Publication and reset are serialized. An admitted
    state write finishes before reset, and a response reaching the owner
    afterwards cannot publish under the old generation. Provider calls never
    hold the publication guard. *)

(** Why a classification pass asked no slot. *)
type lane_standing =
  | Not_published of Runtime_exact_output_registry.publication_error
  | Not_resolved of Runtime_exact_output_registry.lane_resolution_error
      (** No table for the lane, the lane is off, or no slot of it was
          accepted. *)
  | Replacement_in_progress

(** The step of a classification pass at which masc itself failed. *)
type host_step =
  | Reading  (** The Keepers' stores, the ledger, or the reconciled ledger and its log. *)
  | Preparing  (** A search or classification prompt, or the neighbor index. *)
  | Walking  (** No Eio context, or masc's own failure stopped the walk. *)
  | Recording  (** The answer into the ledger and its log. *)
  | Deciding  (** The narrowing refused a request the pass did not give. *)

(** The first observed failed check. This says neither that the other
    checks would have passed nor which underlying event happened first. *)
type withdrawal =
  | Read_scope_changed  (** A captured Keeper's visibility changed. *)
  | Pass_retired  (** The owner stopped or the issued pass was replaced. *)
  | Lane_changed  (** The registry reported a change to this lane. *)
  | Input_committed of Workspace_memory_inputs.losses
      (** The dependencies that failed the first check that retired the request. *)

(** How a classification pass ended (RFC
    curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside §4.6). *)
type step_end =
  | Nothing_pending  (** No observed operator-readable fact needs classification. *)
  | Not_asked of lane_standing
  | Drained  (** Every observed pending fact was classified or is set aside. *)
  | Withdrawn of withdrawal  (** A request lost its authority before publication. *)
  | Lane_silent
      (** A batch met only slots that said nothing, or a fact waits for a
          slot that has not refused it. *)
  | Host_failed of host_step * string  (** The text is shown only. *)

module Search_depths : Map.S with type key = int

type depth_counts = private { subjects : int; with_more : int }

type coverage =
  { original_only : int  (** Subjects searched without a usable plan. *)
  ; omitted_neighbors : int  (** Retrieved references left out of the frame. *)
  ; search_depths : depth_counts Search_depths.t
    (** By actual per-expression limit. Count each searched subject once,
        even if several expressions had additional matches. *)
  ; search_problems : Workspace_memory_search_plan.Problems.t
    (** Distinct observations for the original-only subjects, never a count
        of calls. Does not include failed candidates of a successful search. *)
  }

type visit =
  | Choosing_queries
  | Classifying of { other_sources : int; coverage : coverage }
      (** Counts distinct sources the classifier sees beyond the subjects. *)

type lane_stage =
  | Choosing_slot
  | Waiting_for_slot of string Exact_lane_walk.wait
      (** What was already waiting when no offered seat was available.
          Several candidates can share a queue. None has won the seat yet. *)
  | Measuring_input of string
  | Dispatching_http of string
  | Running_client of string
(** The observed step of the walk. An identifier comes from a candidate
    receipt or the admitted CLI visit. Starting dispatch does not establish
    a provider response. *)

(** What the owner is doing, from when. A projection for operators: the
    curator's own flow never reads it. *)
type activity =
  | Waiting  (** No pass runs. *)
  | Reading_stores of { since : float }
      (** Reading the Keepers' stores and reconciling the ledger. *)
  | Preparing_request of { since : float; facts : int }
      (** Ranking neighbors and rendering a request for [facts] pending facts. *)
  | Walking_lane of { since : float; facts : int; visit : visit; stage : lane_stage }
      (** [since] is the start of the current [stage]. *)
  | Recording_answer of { since : float; facts : int }

(** How the last classification pass ended: with its own end, or by an
    exception raised while the owner did [during]. The owner logs the
    exception and the maintenance tick retries. *)
type pass_end =
  | Ended of step_end
  | Raised of { during : activity; detail : string }

(** Evidence from the inventory this pass actually read. Missing files
    count as known empty. A Keeper can have several unavailable stores. *)
type inventory =
  | Not_collected  (** No inventory was obtained. *)
  | Collected  (** No observation was unavailable. History can still be bounded. *)
  | Partial of
      { ordinary : int; source_bound : int; departures : int
      ; causes : (Workspace_memory_context.gap_reason * int) list
      }
      (** Numbers of Keepers with unavailable evidence of each kind and
          per reason. The same Keeper counts only once for one reason. *)

type progress =
  { subjects : int  (** Operator-readable facts awaiting classification at reconciliation. *)
  ; confirmed : int  (** Assignments confirmed by both ledger and log in this pass. *)
  }
(** A single read, including subjects set aside or waiting for a tick.
    It does not measure the current backlog or the number of World claims. *)

type assignment_history
(** Assignments since this workspace's owner started. Each fact counts
    once per confirmed assignment, with its batch's final stage. Later
    changes to the claim leave that observation intact. No facts, group
    identifiers or reader identities, no replay of earlier owners. *)

type work_history
(** Same lifetime as [assignment_history]. Completed waits, dispatched
    visits at walk closure, search reuse and withdrawn passes. A wait for
    several accounts still counts once. The active stage is separate. *)

(** The last classification pass that ended, and when it ran. *)
type pass =
  { started_at : float
  ; ended_at : float
  ; inventory : inventory
  ; progress : progress option  (** [None] if the scope could not be obtained. *)
  ; coverage : coverage  (** Count only durably recorded assignments. *)
  ; outcome : pass_end
  }

(** The owner's state as an operator reads it. Reading changes nothing. *)
module Status : sig
  type t =
    { pending : bool  (** A wake is queued for the next pass. *)
    ; in_flight : bool
    ; observation_retry : bool  (** The maintenance tick will wake the owner. *)
    ; set_aside : int  (** Facts every slot refused alone. *)
    ; activity : activity
    ; current_inventory : inventory option
        (** The ongoing pass's read, from collection until it moves to
            [last_pass] under the same lock. No raw diagnostics or ids. *)
    ; current_progress : progress option
        (** From the operator's reconciliation until this pass ends.
            A queued wake never adds subjects to this observation. *)
    ; assignment_history : assignment_history
    ; work_history : work_history
    ; last_pass : pass option  (** [None] before the first pass ends. *)
    }

  val read : base_path:string -> (t option, string) result
  (** [Ok None] when this server runs no owner for the physical workspace:
      it does not run the memory lanes, its setup has not finished, or it is
      shutting down. An [Error] names why the workspace path could not be
      resolved. *)

  val to_json : t -> Yojson.Safe.t
end

module For_testing : sig
  type idle_checkpoint
  type idle_result = Owner_idle of idle_checkpoint | Owner_stopped | Owner_missing
  type snapshot =
    { pending : bool
    ; in_flight : bool
    ; observation_retry : bool
    ; stopped : bool
    ; idle_waiters : int
    ; classification : step_end option  (** [None] before a pass ends or after an exception. *)
    ; set_aside : Workspace_memory_ledger.fact_ref list
    }

  val snapshot : base_path:string -> snapshot option
  (** [None] means there is no owner for this physical workspace. *)

  val await_idle : ?after:idle_checkpoint -> base_path:string -> unit -> idle_result
  (** Atomically check idle and subscribe under the owner's mutex. *)

  val is_idle : base_path:string -> bool

  val publication_available : base_path:string -> bool
  (** Nonblocking probe for a subscriber testing reset reentrancy. *)

  val stop : base_path:string -> unit
end
