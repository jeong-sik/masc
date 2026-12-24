(** A display projection. Queue identity and durable records use the
    lossless {!Keeper_event_queue.stimulus_to_yojson}. *)
val project_at : string list -> Yojson.Safe.t -> Yojson.Safe.t
val stimulus : Keeper_event_queue.stimulus -> Yojson.Safe.t
