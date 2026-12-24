(** Persistent ACP children. Each Keeper owns at most one entry. Reuse
    requires the full runtime, capability, working directory and process key
    to match. Closing an entry runs outside the registry lock. *)

type host_cwd = Isolated_per_spawn | Keeper_folder of string
(** A child opens a workspace of its own or runs in the Keeper's folder. *)

type key =
  { keeper_name : string
  ; runtime_id : string
  ; tool_surface_sha256 : Agent_core_sha256.t
  ; process_config_sha256 : Agent_core_sha256.t
  ; cwd : host_cwd
  ; dangerously_skip_permissions : bool
  }

type 'a t

val create : unit -> 'a t
val count : 'a t -> int
val find_opt : 'a t -> key -> 'a option

val install_for_keeper :
  'a t -> key:key -> fresh:'a -> is_alive:('a -> bool) -> close:('a -> unit) -> 'a
(** Retains a live entry with a matching key and closes the losing spawn.
    Otherwise publishes the fresh entry before closing the superseded one. *)

val close_owned_client : close_client:(unit -> 'r) -> stop_owner:(unit -> unit) -> 'r
(** Close the ACP client, then signal its owning switch even if the close fails,
    and return what the close returned. The first failure propagates with its
    original backtrace. *)

val evict_if_same : 'a t -> key:key -> target:'a -> close:('a -> unit) -> unit
(** A delayed cleanup may remove only its own entry, matched by physical identity. *)

val evict_keeper : 'a t -> keeper_name:string -> close:('a -> unit) -> unit

val evict_keeper_if :
  'a t -> keeper_name:string -> matches:('a -> bool) -> close:('a -> unit) -> unit
(** {!evict_keeper} when the Keeper's entry [matches], which runs under the
    registry lock. *)

val evict_all : 'a t -> close:('a -> unit) -> unit
(** Remove all entries, attempt every close, then propagate the first close
    failure with its original backtrace. *)

val evict_idle :
  'a t -> now:float -> idle_ttl_s:float -> last_used_at:('a -> float) ->
  is_busy:('a -> bool) -> close:('a -> unit) -> unit
(** Remove expired idle entries and close them with the same failure
    semantics as {!evict_all}. *)
