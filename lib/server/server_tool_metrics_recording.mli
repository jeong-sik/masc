val start : base_path:string -> unit
(** Reads the kept tool metrics back, then records every dispatched tool call,
    in memory and on disk. A read that fails is logged and leaves the metrics
    as they are. *)
