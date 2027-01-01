(** One routing pass: reads the patches, asks the engine where an event goes, and runs the effects it names.

    Evaluates {!Patchbay_engine.step_trigger} against the live rosters and
    Task ownership and runs the effects it answers with. It keeps nothing
    between events: what waits is a row in a Keeper's queue, and what
    happened is a line of the passage record.
    - [Wake_keeper] -> one row in the receiving Keeper's event queue
      ({!Patchbay_keeper_delivery.deliver_to_keeper}). Every wake takes this path; the cable's wake
      decides only when the Keeper is woken for the row.
    - [Withheld_from_keeper] -> nothing is delivered. A person's Keeper takes
      rows only from a patch with authority over it
      ({!Patchbay_loop_laws.Recipients.admission};
      {!Runtime_account_access.engine_keeper_admission} names whose Keeper
      it is, {!Runtime_account_access.patch_owner_standing_of} whether the
      patch's owner is active, both from one reading of the records). The line says why, as the engine's [held]
      gives it. While whose Keeper or patch it is cannot be read, the patch
      waits, and the line says the owner was not read. A kept source retries
      unless the Keeper's file is known to be absent.
    - [Withheld_delivery_unread] -> the group cannot fill its open
      seats safely or the sending Keeper's membership is unknown.
      A kept source can retry. An incomplete roster records
      [Group_members_unread]. An uncertain prior delivery records a refusal.
    - [Withheld_goal_links_unread] -> nothing is delivered. The cable asks
      for a Goal pointer and the Goal links of the event's Task were not
      read. An undecided filter or gate holds a kept pass for another
      reading. A closed gate lets the source move on.
    - [Withheld_no_member] -> the group has no member the cable reaches.
    - [Withheld_loop] -> nothing is delivered. The event is a turn's end or a
      group falling idle, and the wake, the add-on action or the add-on's new
      reading would start work whose end leads back to that turn with nobody
      choosing a step.
    - [Trigger_addon_refresh] -> live [Observe] dispatch via
      {!Lane_addon_runtime} (non-fatal if no worker is running), judged as
      {!Patchbay_caller.acts_as} the patch.
    - [Trigger_addon_act] -> one [Act] to the add-on's live worker through
      {!Patchbay_addon_host}, recorded in a receipt under
      [<masc_dir>/patchbay/addon-receipts]. Nothing is sent unless exactly one
      live instance belongs to the add-on. When the worker confirms the
      action, [addon:<run_id>/<installation_id>.out.action_completed:<action_id>]
      is published as a routing pass of its own.

    Each effect adds one line to the passage record
    ({!Patchbay_passage_store}) for each cable it came from: whom the event
    was for and what became of the delivery. A line that cannot be written is
    logged and the delivery stands.

    Announces {!Workspace_dataset_event.Patchbay} after the effects of a
    routing step ran, and also when one of them was cancelled: the lines
    already added stand, and the screens read them.

    No numeric hop or turn caps are imposed. *)

val boot_nonce : string
(** 16-character lowercase hex nonce sampled once at process boot ([RFC §7.6]). *)

val fresh_boot_nonce : unit -> string
(** Draw a fresh 16-character lowercase hex boot nonce (8 random bytes). *)

val emit_trigger :
  config:Workspace.config ->
  ?now:float ->
  ?origin_turn_ref:Ids.Turn_ref.t ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_engine.dispatched_effect list
(** Routes a workspace event across the active enabled patches, runs the effects,
    and announces a refresh when there were any. A panel or walk result
    needs its receipt's patch id and sends nothing here. Nothing is read or written
    for the engine itself. Every pass reads the patch files, in a pool job
    when the calling fiber can wait for one. The groups and the Keepers are
    read only for an event that some enabled patch's cable leaves a port for;
    any other event answers [[]] after the patches.

    A patch folder or file that could not be read is not an empty rack,
    since any cable may be in it. This pass routes through the patches it
    read. A source that keeps its row routes nothing then and hands the row
    over again: {!emit_kept}, {!schedule_tick}, {!offer_webhook_sources},
    {!recover_sources}. The rack shows the file that was not read. A file
    that was read and refused, a folder or a link in a patch file's place
    among them, holds nothing back.

    A cable into a group's [dispatch_one] or [quorum] jack hands the event
    first to a member that already took it: one whose queue holds the row or
    one of whose turns took it. With the same eligible membership, a
    change of standing alone cannot redirect a held seat. During a partial
    roster read a new seat requires confirmed absence for every omitted
    candidate. A source can retry a shortage that a new reading could fill.

    A Keeper's queue that does not take the event leaves a [Refused] line in
    the passage record. For {!emit_trigger} (events with no kept source), the
    event is not sent again. For kept sources ({!emit_kept},
    {!offer_webhook_sources}, {!recover_sources}), a retryable Keeper delivery
    failure (queue storage or reaction-ledger read error, unreadable Keeper
    identity, uncertain group, filter or gate, or webhook body grant error)
    leaves the source row pending. A settled refusal (a Keeper whose shutdown
    holds its intake ({!Keeper_shutdown_intake_fence}), an unregistered
    webhook recipient, or an Add-on refresh, Add-on act, panel
    deliberation or walk refusal) leaves a line in the passage record and passes so
    one stalled or broken target does not block every other receiver behind it. *)

val walk_exits : config:Workspace.config -> Patchbay_walk_host.exits
(** How a walk's result leaves ({!Patchbay_walk_host}): one reading of the
    enabled patches, and one routing step by that reading through the cables
    the result waits on. A cable whose receiver has to be asked again waits
    for the next maintenance tick; one whose filter, Gate or Switch let
    nothing through, or whose receiver refused for good, got nothing. *)

val next_event_id : prefix:string -> string

val config_root_of : Workspace.config -> string

val broadcast_patchbay_updated : unit -> unit

val gate_reader : config:Workspace.config -> groups:(Patchbay_engine.group_roster list * (Patchbay_first_class.slug -> string option) * (Patchbay_first_class.slug -> String.t Patchbay_loop_laws.Roles.roster) * String.t list) Lazy.t -> assuming:(Patchbay_first_class.slug * String.t) option -> Patchbay_signal.gate_condition -> Patchbay_engine.gate_reading

val preview_draft :
  config:Workspace.config ->
  reading:Runtime_account_access.reading ->
  caller:Auth_gate.authenticated ->
  source:Patchbay_first_class.module_addr ->
  owner:string option ->
  patch:Patchbay_toml.patch_doc ->
  Patchbay_producer.t ->
  Patchbay_engine.preview option
(** Decide fresh events on this draft alone, with no previous receipt.
    Partially apply through [owner] within one rehearsal to share the
    example's performer, roster and gate readings across patch versions.
    Pass one document per decision so cables cannot merge across versions.
    The skipped cables explain filters and branches that stopped the event
    without an effect. [None] means the event is not heard at that module.
    A non-operator cannot read the approval queue. This cannot send or record the result. *)

type subject_owner =
  | Owner_in_backlog
      (** The performer the backlog names when routing runs. *)
  | Owner_at_event of string option
      (** The performer the event itself names: a Task move's, as the move
          committed it. [None] when it names none. *)

type patches_read = {
  enabled : Patchbay_toml.patch_doc list;
  unread : string list;
}

val read_patches : ?panel_patch_id:string -> config_root:string -> unit -> patches_read
(** For a panel result, [unread] includes a refusal to parse or validate
    the patch named in its receipt. Other malformed files stay out. *)

val patches_unread_detail : string list -> string

type pass = {
  passed_at : float;
  revision_for : string -> Agent_core_sha256.t option;
      (** The configuration selected when planning, including when a
          schedule settles later. [None] for a patch outside the pass. *)
  unread : string list;
      (* The patch folder or files that could not be read
         ([patches_read]). *)
  receiver : string -> string Patchbay_loop_laws.Recipients.receiver;
      (* Whose Keeper a name is, in the reading the effects were chosen
         with. *)
  effects : Patchbay_engine.dispatched_effect list;
  run :
    Patchbay_engine.dispatched_effect list ->
    (Patchbay_engine.dispatched_effect * Patchbay_keeper_delivery.delivery_outcome) list;
}

type on_refusal = Patchbay_loop_laws.Source.policy =
  | Keep_every_refusal
      (* The source hands the row over again on any refusal, including a
         Keeper shutdown fence. For a row that is for one Keeper alone:
         nothing else waits behind it. *)
  | Keep_retryable

type keep_reason =
  | Kept_server_stopping of string
  | Kept_receiver_refused of string

type kept_row = Row_done | Row_kept of keep_reason

val server_stopping : string

val after_pass : on_refusal:Patchbay_loop_laws.Source.policy -> (Patchbay_engine.dispatched_effect * Patchbay_keeper_delivery.delivery_outcome) list -> kept_row

val kept_pass_outcomes : on_refusal:Patchbay_loop_laws.Source.policy -> (unit -> pass) -> (Patchbay_keeper_delivery.delivery_outcome list, string) result

val kept_pass : on_refusal:Patchbay_loop_laws.Source.policy -> (unit -> pass) -> (unit, string) result

val left_a_row : Patchbay_keeper_delivery.delivery_outcome -> bool

type via =
  | Every_cable
  | Every_cable_of of patches_read
      (** Every cable, by a reading the caller made. *)
  | Panel_cables of string
  | Walk_cables of {
      patches : patches_read;
      patch_id : string;
      cable_ids : string list;
    }

val route_trigger : config:Workspace.config -> ?now:float -> ?goal_links:Patchbay_signal.goal_links -> ?origin_turn_ref:Ids.Turn_ref.t -> subject_owner:subject_owner -> Patchbay_signal.trigger_envelope -> Patchbay_engine.dispatched_effect list

val emit_best_effort : label:string -> config:Workspace.config -> ?now:float -> ?goal_links:Patchbay_signal.goal_links -> ?origin_turn_ref:Ids.Turn_ref.t -> ?subject_owner:subject_owner -> Patchbay_signal.trigger_envelope -> unit

val plan :
  config:Workspace.config ->
  ?now:float ->
  ?happened_at:float ->
  ?goal_links:Patchbay_signal.goal_links ->
  ?outcome:Keeper_event_queue.work_outcome ->
  ?rejection:Patchbay_task_input.rejection ->
  ?origin_turn_ref:Ids.Turn_ref.t ->
  ?via:via ->
  subject_owner:subject_owner ->
  Patchbay_signal.trigger_envelope ->
  pass
(** Only a deliberation or walk receives the Task rejection. It stays out
    of the signal, Keeper messages and the passage record. *)

val emit_for_addon : config:Workspace.config -> Patchbay_addon_host.emit
(** An add-on action's completion is heard across the workspace. *)

val emit_for_panel : config:Workspace.config -> Patchbay_panel_host.emit
(** A panel's result goes to the patch in its receipt. Replaying a pending
    result uses the same route as the first delivery. A refusal to read
    that patch keeps the receipt pending. Deleting or disabling the patch
    withdraws its listeners, so later edits cannot revive the result. *)
