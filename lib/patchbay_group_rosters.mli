(** Who is in each Keeper group, what each member is doing, and which declarations could not be read. *)

val keeper_status : base_path:string -> string -> Patchbay_engine.member_status
(** A Keeper's standing as a group member, read from the registry and its
    queue when asked. [Member_stopped]: not registered, held by its lifecycle
    (paused or latched), in a phase other than [Running], or with its queue
    closed for a shutdown, so a wake does not reach it. [Member_busy]:
    running, and in a turn, waiting for inference, or about to open a turn
    with no further event. A turn is about to open while the queue holds a
    row the heartbeat follows up at once or wakes for at its tick
    ({!Keeper_arrived_stimuli.follows_up_at_once},
    {!Keeper_arrived_stimuli.wakes_at_tick}); such a row gets its turn at the
    next periodic boundary at the latest. A turn is also about to open while
    a heartbeat cycle is due or under way and still before its turn (a wake
    is latched for the Keeper, or its cycle has started and its turn has
    not) and the queue holds a row other than a carried one
    ({!Keeper_keepalive_signal.carried}). A cycle whose request waits behind
    the Keeper's chat turn is under way for as long as it waits. A queue that
    cannot be read counts as holding such a row. A low row the heartbeat does
    not follow up waits for the periodic boundary and does not count; a
    [carry] cable's row is one. A row the heartbeat cannot use
    ({!Keeper_arrived_stimuli.usable_wake_input}) stays queued for inspection
    and does not count either. A channel message that no turn can take
    ({!Keeper_channel_row.opening}) does not count, nor does a fork with
    neither turn authority, or one proven missing or addressed to a different
    lifetime.
    Schedules, carry and active turns keep their own rules.
    [Member_idle]: running with none of these. *)

val load_rosters :
  base_path:string -> config_root:string -> Patchbay_engine.group_roster list
(** Each group of {!load_group_members} with whether a wake reaches each of its
    members now ({!keeper_status}): the rosters routing reads. *)

val load_group_members :
  base_path:string ->
  config_root:string ->
  (Patchbay_first_class.slug * string list) list
(** Each group with the names of its Keepers, as the engine's rosters name
    them: the Keepers the engine admits whose declaration names the group.
    Read when asked. Saving a patch reads it to see which cables close a loop
    ({!Patchbay_toml.save_atomic}). A group file or a Keeper's declaration
    that did not load gives no member here, as a Keeper that joins a group
    after the save gives none: a loop such a member closes is kept back when
    the event is routed ([Patchbay_engine.Withheld_loop]) and shown on the
    rack. *)

val unplaced_status : base_path:string -> string -> Patchbay_engine.member_status

val owner_standing_in : Runtime_account_access.reading -> string -> Patchbay_loop_laws.Recipients.standing

type group_index

type members_unread = {
  groups_dir : string option;
      (* Why the groups directory was not listed. *)
  keepers_dir : string option;
  groups : group_index;
      (* The declaration index used to resolve membership in this same pass. *)
  aliases : string list;
      (* Refused claims with no file of their own. Check past delivery
         without counting a second seat or inventing a sender. *)
  memberships : (string * Patchbay_first_class.slug) list;
      (* Confirmed declarations whose own group could not be read. *)
  declarations : (string * string) list;
      (* A Keeper the engine admits, and why its declaration did not load. *)
}

val read_group_members : owner_of:(String.t -> Runtime_account_access.engine_keeper_admission) -> base_path:string -> config_root:string -> (Patchbay_first_class.slug * string list) list * members_unread

val group_scan : members_unread -> Patchbay_first_class.slug -> string Patchbay_loop_laws.Roles.roster

val group_goals : members_unread -> Patchbay_first_class.slug -> Patchbay_signal.group_goals
(** The group's references from the same directory scan as membership.
    Unread Keeper declarations do not obscure a readable group file. *)

val members_unread_of : members_unread -> Patchbay_first_class.slug -> string option

val source_unread : owner_of:(String.t -> Runtime_account_access.engine_keeper_admission) -> members_unread -> Patchbay_first_class.slug -> String.t -> bool

val group_of_jack : Patchbay_first_class.in_jack -> Patchbay_first_class.slug option

val rosters_of : base_path:string -> (Patchbay_first_class.slug * string list) list -> Patchbay_engine.group_roster list

val routes_by_owner : Patchbay_toml.patch_doc list -> bool

val preload_task_owners : config:Workspace.config -> string Map.Make(String).t

val make_owner_of_subject : task_owners:string Map.Make(String).t -> subject_key:string -> string option
