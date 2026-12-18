(** Operator enrollment, read from [keeper-forks.toml] in the workspace's
    resolved config root. A missing entry grants nothing. A zero slot count
    pauses starts, retaining pending work and access to prior results. *)
type t

type targets = (string * string list) list
(** A workspace, guild or installation, and its exact channels or outputs. *)

type entry = private
  { uid : Keeper_id.Uid.t
  ; slots : int
  ; panels : targets
  ; slack : targets
  ; discord : targets
  }

val make_entry :
  uid:Keeper_id.Uid.t -> slots:int -> panels:targets -> slack:targets -> discord:targets ->
  (entry, string) result
(** The rules [parse] reads a file by: nonnegative slots, scopes and
    targets nonblank and without surrounding space, no scope or target
    twice. *)

val one_destination : Keeper_continuation_channel.t option list -> bool
(** Either purely private work or a single exact, routable destination.
    A mixed batch carries no grant to manage or start private work. *)

val parse : string -> (t, string) result
val path : base_path:string -> string
val load : base_path:string -> (t, string) result
val is_empty : t -> bool
val entry : t -> keeper:string -> entry option

val set_entry : t -> keeper:Keeper_id.Keeper_name.t -> entry option -> t
(** Replaces one Keeper's entry where it stands, appends a new one, or
    removes it. Every other entry keeps its place and values. *)

val equal : t -> t -> bool

val render : t -> string
(** The whole file, written from the typed values: comments do not survive.
    [parse (render p)] reads back a policy [equal] to [p]. *)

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
