(** The runs of one chat request, as its journal holds them.

    A request can run more than once. It waits and goes on, or the end of the
    process cuts a run and the request runs again at the next start. All its
    runs are in one journal, one after another, and each opens with its
    [Run_started]. A reader that judges a journal has to ask run by run: that
    one run was cut says nothing about the run after it. *)

type t

val of_journal : Keeper_chat_event_log.journaled_event list -> t list
(** In journal order. An append can fail, so the journal can miss a
    [Run_started]. Events before the first one are a run of their own, and the
    events of a later run without its start belong to the run before it. *)

val entries : t -> Keeper_chat_event_log.journaled_event list
(** Never empty. *)

val first_seq : t -> int
(** The number of its first event. *)

val last_seq : t -> int
val has_start : t -> bool

val has_end : t -> bool
(** Whether the journal has an end for it
    ({!Keeper_chat_run_signal.is_terminal}). A run that the end of the process
    cut has none, until the request fails and its settlement writes one. *)

(** {1 The keys of the rows} *)

val named_key :
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  string list ->
  (Keeper_chat_delivery_identity.delivery_key, string) result
(** A key for rows of the request that cannot stand under the request's own.
    Different names make different keys. *)

val later_run_key :
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  first_seq:int ->
  (Keeper_chat_delivery_identity.delivery_key, string) result
(** The key of the tool rows of a run after the first. Every run numbers its
    calls from zero, so the number of its first event names it. *)

val before_run_key :
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  first_seq:int ->
  (Keeper_chat_delivery_identity.delivery_key, string) result
(** The key of the rows that the run starting at [first_seq] writes for the
    calls of runs before it. *)

val cancelled_in_queue_key :
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  (Keeper_chat_delivery_identity.delivery_key, string) result
(** The key of the rows that a cancel in the queue writes for the calls of the
    runs that were cut. No run follows to write them. *)

val owns_key : t -> Keeper_chat_delivery_identity.delivery_key -> bool
(** Whether the run wrote its tool rows under this key, given that it ran for
    the request that the key names. The request's own key is the one of its
    first run, and that run starts at 0. *)
