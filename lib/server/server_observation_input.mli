(** Original source inputs shared by server freshness workers and mounted
    Dashboard readers. Snapshot output is never another input. *)

type keeper_change =
  | Phase of { previous : Keeper_state_machine.phase; current : Keeper_state_machine.phase }
  | Composite
  | Row
  | Turn
  | Turn_preview
  | Chat
  | Native_tasks
  | Child_content
  | Memory_journal
  | Async_requests
  | Asks
  | Tool_approval_waits
  | Tool_approval_mode
  | Event_queue
  | Waiting_inventory of Keeper_waiting_inventory_broadcast.source

type store_change =
  | Schedule
  | Goals
  | Runtime_config
  | Skill_catalog
  | Lane_addon_exports
  | Tools

type gate_change =
  | Approvals
  | Rules
  | Mode
  | External_mode
  | Installation_asks of string

type t =
  | Dataset of Workspace_dataset_event.dataset
  | Keeper of { keeper : string; change : keeper_change }
  | Every_keeper_row
  | Chat_operation of { keeper : string; operation_id : string }
  | Gate of gate_change
  | Connector of string
  | Store of store_change
  | Agent_core of { keeper : string }
      (** A run, tool or turn row the event bridge wrote for this Keeper. *)
  | Telemetry_sample
      (** A committed [Dashboard_agent_core_bridge] sample. The published
          entry, shared timestamp and matching provider/model identity are
          checked; metric rows and provider/model labels are not retained. *)
  | Telemetry_gap
      (** A coverage-gap append in this exact workspace; the row is not
          retained. *)
  | Keeper_tool_call of { keeper : string }
      (** An actual canonical tool-call ledger append, including async flush. *)
  | Keeper_approval_audit of { keeper : string; event : Keeper_approval.Audit.event }
      (** An actual approval audit row; no tool arguments or decision text. *)
  | Workspace_agent_signal of { agent : string }
      (** An original source-dated agent record changed; heartbeat-only writes
          move the [last_seen] the execution [agents] section carries without
          changing the Clients roster. *)

val of_event : Sse.external_event -> t option
(** Validate exact wire names and input identities. Unknown or malformed
    input, whole snapshot output and [Dashboard_observation] are ignored.
    Only the exact JSON-RPC 2.0 [notifications/tools/list_changed]
    notification is unwrapped; protocol replies, requests with an id and
    other notification methods are not observation inputs.
    No rows or tool/chat
    content are retained in [t]. *)

val subscribe :
  sw:Eio.Switch.t -> base_path:string -> ?observer_instance_id:string ->
  (t -> unit) -> unit
(** Subscribe before the initial read.
    Instance and visibility selection belong to {!Sse.subscribe_publication_inputs}.
    Non-external observer publications (Schedule, Goal and exports included)
    use that same exact publication boundary. Coverage gaps, tool calls,
    approval audits and agent records use their own after-write hooks.
    Callbacks are synchronous and must not
    block or yield. Switch release unsubscribes only this listener. *)
