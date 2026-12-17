(** Operator enrollment, read from [keeper-forks.toml] in the workspace's
    resolved config root. A missing entry grants nothing. A zero slot count
    pauses starts, retaining pending work and access to prior results. *)
type t

val one_destination : Keeper_continuation_channel.t option list -> bool
(** Either purely private work or a single exact, routable destination.
    A mixed batch carries no grant to manage or start private work. *)

val parse : string -> (t, string) result
val load : base_path:string -> (t, string) result
val is_empty : t -> bool
val binding : t -> keeper:string -> uid:Keeper_id.Uid.t option -> Keeper_fork_report.enrollment
val observe : base_path:string -> keeper:string -> uid:Keeper_id.Uid.t option ->
  Keeper_fork_report.enrollment
(** A name match without a matching current UID confers no permission. *)
val slots : t -> keeper:string -> uid:Keeper_id.Uid.t option -> int
val allows_panel : t -> keeper:string -> uid:Keeper_id.Uid.t option ->
  reactive:bool -> installation:string -> output:string -> bool
(** The registered identity must also have current reaction authority and
    an explicit grant for this installation and output. *)

val allows_dialogue : t -> keeper:string -> uid:Keeper_id.Uid.t option ->
  reactive:bool -> Keeper_fork_dialogue.address -> bool
(** An exact channel entry in the original workspace. A Slack root
    inherits its channel. A Discord thread needs its own channel id. *)
