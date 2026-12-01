(** Persistent ACP children. Each Keeper owns at most one entry. Reuse
    requires the full runtime, capability, working directory and process key
    to match. Closing an entry runs outside the registry lock. *)

type host_cwd = Isolated_per_spawn | Keeper_folder of string

type key =
  { keeper_name : string
  ; runtime_id : string
  ; tool_surface_sha256 : string
  ; process_config_sha256 : string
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

val evict_if_same : 'a t -> key:key -> target:'a -> close:('a -> unit) -> unit
(** A delayed cleanup may remove only its own entry, matched by physical identity. *)

val evict_keeper : 'a t -> keeper_name:string -> close:('a -> unit) -> unit
val evict_all : 'a t -> close:('a -> unit) -> unit
val evict_idle :
  'a t -> now:float -> idle_ttl_s:float -> last_used_at:('a -> float) ->
  is_busy:('a -> bool) -> close:('a -> unit) -> unit
