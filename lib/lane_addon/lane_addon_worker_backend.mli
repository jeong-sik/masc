(** Starts, stops, recovers and sweeps the worker of a package, in a container or as a host process. *)

val register_sampling_factory :
  (sw:Eio.Switch.t -> store:Lane_addon_store.t -> instance_id:string ->
    package:Lane_addon_types.package -> binding:Yojson.Safe.t ->
    (Lane_addon_sampling.t, string) result) -> unit
(** Server-owned model boundary, registered before configuration maintenance.
    Construction must perform no I/O, credential resolution, provider call or
    store write: it validates the exact instance, package, binding and host route
    and returns a closure. It is called before the entry is persisted with the
    root switch; that validation closure is discarded. Worker startup constructs
    its actual callback again with the worker lifetime switch. Disabled packages
    do not request a callback. Construction refuses stores outside the registered
    workspace. Invocation must retain model requests before invoking a provider. *)

val override : Lane_addon_instance.backend option ref

val sampling_factory :
  (sw:Eio.Switch.t -> store:Lane_addon_store.t -> instance_id:string -> package:Lane_addon_types.package -> binding:Yojson.Safe.t -> (Lane_addon_sampling.t, string) result) option ref

val prepare_sampling_handler :
  sw:Eio.Switch.t -> store:Lane_addon_store.t -> instance_id:string ->
  package:Lane_addon_types.package -> binding:Yojson.Safe.t ->
  (Lane_addon_sampling.t option, string) result

val browser_source_table :
  Browser_configuration.t option -> backend:Browser_lane.Backend.t ->
  'a Browser_configuration.source -> ('a, string) result
(** The table a browser worker starts its source from: [Error] when no
    runtime.toml was loaded or it has no table for that source. *)

val backend :
  store:Lane_addon_store.t -> artifact_store:Tool_blob_store.t -> unit ->
  Lane_addon_instance.backend
