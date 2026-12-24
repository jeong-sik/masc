(** Read-only GraphQL projection of the non-hierarchical Keeper Gate
    ([Query.dashboardGate], backing [/api/v1/dashboard/gate]).

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Warm reads reuse versioned {!File_version_cache.Strict} and
    audit-generation caches; cold reads offload disk I/O via
    {!Domain_pool_ref.submit_io_or_inline}. *)

(** Whose rows an answer holds. *)
type reader =
  | Decides_requests of { decides : string -> bool }
      (** Every Keeper's requests, decisions and rules. A request holds its
          original input only when [decides] says of its Keeper that the caller
          may decide it. *)
  | Reads_keepers of (string -> bool)
      (** The requests, decisions and rules of the Keepers the function lets
          the caller read. The history page counts these Keepers' decisions
          alone. *)

type authorized =
  { config : Workspace.config
  ; reader : reader
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  keeper:('ctx, 'keeper) Graphql_node_ref.pointed ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize ~keeper] returns [[ dashboardGate ]].
    [authorize] must enforce [CanReadState] before accessing workspace Gate
    state, and give {!Decides_requests} only to a caller that holds
    [CanAdmin], with {!Keeper_access.gate_decider} as [decides]. *)

module For_testing : sig
  val clear_caches : unit -> unit
  (** Drop all process-local caches so tests begin from a clean cold state. *)

  val recent_resolved_cache_misses : unit -> int
  (** Count of cold [Keeper_approval.Audit.list_recent_resolved] scans executed
      since process start or the last {!clear_caches}. *)
end
