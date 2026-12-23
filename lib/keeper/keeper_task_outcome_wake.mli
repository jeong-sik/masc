(** Queue the completion authority's verdict for its producer. The typed wake
    policy chooses when a committed verdict may start a turn. *)

type delivery =
  | Previously_settled of { keeper_name : string }
  | Queued_for_later of { keeper_name : string }
  | Signaled of { keeper_name : string }
  | Durable_deferred of {
      keeper_name : string;
      wakeup : Keeper_registry.wakeup_outcome;
    }
  | Durable_wake_failed of { keeper_name : string; detail : string }
  | Unroutable_producer of { producer : string; task_id : string }
  | Producer_identity_lookup_failed of {
      producer : string;
      task_id : string;
      detail : string;
    }
  | Durable_queue_failed of { keeper_name : string; detail : string }

val producer_keeper :
  config:Workspace_utils_backend_setup.config ->
  producer:string ->
  task_id:string ->
  (string, delivery) result
(** The Keeper whose durable queue receives a verdict about [task_id],
    resolved by {!Keeper_producer_route}. [Error] is the delivery that ends the
    attempt before any queue write: [Unroutable_producer] when no Keeper
    carries the producer's name, [Producer_identity_lookup_failed] when a meta
    file sits at the name but this binary cannot read it. *)

val notify_and_wake :
  wake_policy:Keeper_keepalive_signal.stimulus_wake_policy ->
  notify:(unit -> unit) ->
  base_path:string ->
  keeper_name:string ->
  delivery
(** Wake the Keeper for a row its queue already holds: run [notify], then
    signal at once ([Now]), register the next tick ([At_tick]) or do neither
    ([Carry]). The row is durable, so an exception is [Durable_wake_failed] and
    no wake is a failed delivery. *)

val wake_producer_keeper :
  wake_policy:Keeper_keepalive_signal.stimulus_wake_policy ->
  publication:Keeper_registry_event_queue.verdict_publication ->
  config:Workspace_utils_backend_setup.config ->
  keeper_name:string ->
  delivery
(** A settled verdict skips notification and wakeup. For pending work,
    publish the queue change, then apply the producer's selected timing.
    A carried verdict stays pending. A tick registers the next boundary. *)

type approval_outcome = Approval_delivery of delivery | Approval_superseded

val wake_approved_producer :
  config:Workspace_utils_backend_setup.config ->
  item:Masc_domain.pending_completion_approval ->
  approval_outcome
(** Publish the exact pending item while intake is open. [Approval_superseded]
    skips both publication and acknowledgement of a retired source. Apply the
    wake policy outside the admission, backlog and queue locks. *)
