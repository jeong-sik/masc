(** Which rows of a Keeper's queue a schedule left there: the row the
    scheduler queued for an occurrence, and the row a cable carried from
    [schedule:<id>.out.tick].

    A cable's row names only the event it carried. The events of a schedule's
    occurrences come from its wake records, which name every attempt to hand
    one over, and {!Patchbay_loop_laws.Tick.of_schedule} compares them. The
    records are pruned by {!Schedule_store.terminal_wakes_retained_per_schedule},
    so the row of an occurrence older than those is not known as the
    schedule's. *)

val left_in :
  ?except:string ->
  Schedule_store.state ->
  covers:(schedule_instance_id:string -> schedule_id:string -> bool) ->
  Keeper_event_queue.stimulus -> bool
(** The selector for a caller that has checked the ledger's provenance. *)

val left_by :
  ?except:string ->
  Workspace.config ->
  covers:(schedule_instance_id:string -> schedule_id:string -> bool) ->
  (Keeper_event_queue.stimulus -> bool, string) result
(** Tells a row of a schedule that [covers] accepts from any other row. The
    rows of the occurrence [except] do not count. [Error] when the schedule
    ledger could not be read. *)
