(** The exact-output slots of a model order, for a question of the host that has
    no lane of its own in runtime.toml. The judge of a patch is asked through
    these (RFC a-patch-chooses-what-sits-in-an-agent-core-hook §2.3): it comes
    and goes with its patch, so no lane is declared for it. *)

type unavailable =
  | Order_missing of string
      (** runtime.toml has no [\[runtime.orders.<name>\]] of this name. *)
  | No_default_order
      (** No order was named, and no configuration is loaded or the process has
          no default route. *)
  | Registry_unavailable of Runtime_exact_output_registry.publication_error

val unavailable_to_string : unavailable -> string

val resolve
  :  order:string option
  -> (Runtime_exact_output_registry.resolved_lane, unavailable) result
(** The slots of the order with this name, in the order its steps are written,
    as things stand now. [None] is the order that [\[runtime\].default] names.
    While a save of runtime.toml is being written, the calling fiber waits for
    it ({!Runtime_exact_output_registry.await_current}).

    The accounts are left out as for a job that follows the default order: one
    that is off or takes no job ({!Runtime_schema.takes_jobs}) is not called,
    and neither is a model the frozen catalog has no target for. The list is
    empty when that leaves nobody. *)
