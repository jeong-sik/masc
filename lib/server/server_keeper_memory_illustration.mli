(** Owner-bound access and dispatch for private, memory-derived artwork. *)
type claim_refusal =
  | Keeper_access_refused of Server_auth_gate_wrappers.keeper_access_refusal
  | Current_memory_refused of Keeper_generate_image.postcard_memory_error
  | Scene_changed
  | Scene_equipment_unavailable
  | Scene_generator_unavailable of [ `Operator | `Person ]

type renderer =
  authority:Keeper_generate_image.postcard_authority -> base_path:string -> keeper:string ->
  reserve_dispatch:(unit -> (unit, Keeper_generate_image.postcard_dispatch_error) result) ->
  read_claim:(unit -> (string, claim_refusal) result) -> unit ->
  (string * string, claim_refusal Keeper_generate_image.postcard_error) result

type reauthorize = unit ->
  (Auth_gate.authenticated * Authz_state.t, Server_auth_gate_wrappers.keeper_access_refusal) result

val headers : (string * string) list
val respond : Http_reqd.t -> status:Httpun.Status.t -> Yojson.Safe.t -> unit
val error : Http_reqd.t -> Httpun.Status.t -> string -> unit
val memory_error : Http_reqd.t -> Keeper_generate_image.postcard_memory_error -> unit
val store_error : Http_reqd.t -> Keeper_memory_postcard_store.error -> unit
val with_authorized : Http_reqd.t -> reauthorize -> (Auth_gate.authenticated -> Authz_state.t -> unit) -> unit
val in_progress : string * string * string * string -> bool
val source_error : Http_reqd.t -> claim_refusal -> unit
val generate : kind:[ `Postcard | `Scene ] -> render:renderer -> reauthorize:reauthorize -> base_path:string -> keeper:string ->
  binding:Keeper_memory_writers.binding -> source_id:string -> current:(unit -> (string, claim_refusal) result) ->
  completed:((Keeper_memory_postcard_store.inventory, Keeper_memory_postcard_store.error) result -> unit) ->
  Http_reqd.t -> Keeper_memory_postcard_store.t -> string -> unit
