(** Persisted Keeper stimuli and queue snapshots. *)

val stimulus_to_yojson : Keeper_event_stimulus.stimulus -> Yojson.Safe.t
val stimulus_of_yojson : Yojson.Safe.t -> (Keeper_event_stimulus.stimulus, string) result

val encode_queue : length:int -> Keeper_event_stimulus.stimulus list -> Yojson.Safe.t
(** [length] is the cached length of the FIFO supplying the items. *)

val decode_queue_items : Yojson.Safe.t -> (Keeper_event_stimulus.stimulus list, string) result
