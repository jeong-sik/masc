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
val enrolled : t -> keeper:string -> bool
val slots : t -> keeper:string -> int
val allows_panel : t -> keeper:string -> installation:string -> output:string -> bool
(** Exact installation and output. A general fork never grants an effect. *)
