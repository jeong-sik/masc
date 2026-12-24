(** Deliver a committed Task cancellation to the Keeper that authored the Task.

    Cancellation is the one terminal Task outcome with no reader. Completion
    posts a verdict to Board and submission posts a request, but a cancellation
    wrote a backlog field and an activity row and stopped there.

    The author is resolved from [created_by]. An agent's self-cancellation
    enqueues nothing: the author already knows. Operator and system actors are
    not Keeper agents, including when their identity matches a lane name. *)

type outcome =
  | Delivered of { keeper_name : string }
  | Already_present of { keeper_name : string }
  | Not_cancelled
      (** The committed status is not [Cancelled]; other terminal outcomes have
          their own Board projection. *)
  | Self_cancelled
      (** The canceller authored the Task. *)
  | No_author
      (** The Task carries no [created_by], so there is no addressee. Not an
          error: tasks may be filed without a recorded author. *)
  | Author_not_a_keeper of { author : string }
      (** [created_by] resolves to no Keeper lane — an operator or a client id.
          Not an error: there is no lane to wake. A Keeper whose shutdown
          finalized while retaining its meta still presents a lane here
          and is not filtered out: that decision belongs to the durable intake
          gate in {!Keeper_registry_event_queue}, which admits every retention
          other than [Remove_meta] for all stimulus producers alike. *)
  | Author_lookup_failed of { author : string; detail : string }
      (** Whether [created_by] names a Keeper could not be read
          ({!Keeper_producer_route.resolve}), so no queue is known to be the
          author's. Nothing is enqueued. A record that was read and does not
          decode is no such failure: it names its Keeper, whose queue keeps
          the row until it starts again. *)
  | Canceller_lookup_failed of { agent_name : string; detail : string }
      (** Whether the agent is a Keeper could not be read. Nothing is enqueued:
          neither the self-cancellation check nor the wake can be decided. An
          agent whose record does not decode is a Keeper.
          Operator/system identities do not perform this lookup. *)
  | Enqueue_failed of { keeper_name : string; detail : string }

val outcome_label : outcome -> string
(** Stable snake_case tag for logs and delivery telemetry. *)

val notify_author :
  config:Workspace.config -> actor:Workspace_hooks.task_terminal_actor ->
  task:Masc_domain.task -> outcome
(** Use the captured committed Task, without re-reading its current backlog
    row. When it is [Cancelled] by someone other than its author, enqueue a
    durable [Task_cancelled] stimulus on the author's lane. Who cancelled
    decides the row's urgency and the wake
    ({!Keeper_stimulus_wake_policy.cancellation_wake_policy}).
    Every non-delivery is a typed outcome a caller can surface. *)
