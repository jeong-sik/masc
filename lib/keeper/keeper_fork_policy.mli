(** Operator enrollment, read from [keeper-forks.toml] in the workspace's
    resolved config root. A missing entry grants nothing. A zero slot count
    pauses starts, retaining pending work and access to prior results. *)
type t

val parse : string -> (t, string) result
val load : base_path:string -> (t, string) result
val enrolled : t -> keeper:string -> bool
val slots : t -> keeper:string -> int
val allows_panel : t -> keeper:string -> installation:string -> output:string -> bool
(** Exact installation and output. A general fork never grants an effect. *)
