(** The provider admission pools of a runtime list, each pool once (RFC
    runtime-and-infra-screens-lead-with-counts-and-spend D3).

    A pool is the set of runtimes whose sends wait for one admission
    scheduler. The pools are derived from the loaded runtimes on every read;
    nothing about them is stored. *)

(** The admission scope a configuration's sends wait in: its named
    [admission_account], or its endpoint and credential. *)
val scope_json : Llm_provider.Provider_config.t -> Yojson.Safe.t

(** A scheduler's slots and queue, [null] when no scheduler answers. *)
val snapshot_json : Llm_provider.Slot_scheduler.snapshot option -> Yojson.Safe.t

(** [Some (runtime_id, sealed)] when a send of [sealed] waits in an operator
    pool: it declares [max_concurrent_requests] and carries the operator's
    credential. A person's key is injected per caller, so its template names
    no pool. *)
val member_of_api
  :  runtime_id:string
  -> Runtime_account_access.api_sealed
  -> (string * Runtime_account_access.api_sealed) option

(** {!member_of_api} of an Agent Core runtime; [None] for every other
    execution. *)
val member : Runtime_instance.t -> (string * Runtime_account_access.api_sealed) option

(** The runtime ids of each pool, in the order each pool's first member
    appears. Two members share a pool when
    {!Runtime_account_access.same_api_admission_endpoint} says so. *)
val group : (string * Runtime_account_access.api_sealed) list -> string list list

(** One row per pool of [members]: [pool] ([pool:N], meaningful within one
    read), [scope], [runtime_ids] and the pool's [snapshot]. *)
val pools_json : (string * Runtime_account_access.api_sealed) list -> Yojson.Safe.t

(** {!pools_json} of the members among [runtimes]. *)
val json : Runtime_instance.t list -> Yojson.Safe.t
