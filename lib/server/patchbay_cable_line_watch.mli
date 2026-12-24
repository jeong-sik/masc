(** Announces dataset [patchbay] when a row a cable added leaves its Keeper's
    queue, and when such a Keeper's queue can no longer be read or can be read
    again (RFC a-notice-names-the-read-that-changed §3.8, server 2).

    The patchbay draws, for each cable, the rows it added that still wait:
    passage lines that delivered a row, less the rows the Keepers' queues no
    longer hold. Routing announces when a row comes in. A turn that takes a
    row only commits the queue, so the drawing would stay as it was.

    The watch keeps the rows cables added, and, for each Keeper they name,
    the rows its queue held or that the queue was not read. It announces when
    a computation finds a row gone from a queue that was not gone before,
    or a different set of unread queues: the patchbay names those queues. It
    compares rows, not counts: removing a day file takes rows away, and a
    count could hide a new row behind a removed one.

    Only a queue commit wakes the watch. A queue that stops or starts being
    readable without one (a Keeper leaving the registry whose durable queue
    does not load) is announced at the next queue commit.

    Every Keeper a [Delivered] line names is watched, member of a group or not,
    the target of a [keeper:<name>] cable too. A row a panel fork took never
    entered a queue; the watch finds it gone the first time and announces
    once. The patchbay reads the same answer again then; it misses nothing. *)

val can_wake : Server_observation_input.t -> bool
(** Only a queue commit: [Event_queue] and its waiting rows. Routing's notice
    and the watch's own notice ([Dataset Patchbay]) do not wake it. *)

type reading
(** The rows cables added, and for each Keeper they name, what its queue holds
    or that it was not read. *)

val read :
  masc_root:string ->
  now:float ->
  queue:(string -> (string list, string) result) ->
  (reading, string) result
(** Reads every row a [Delivered] line of the passage record added
    ({!Patchbay_passage_store.delivered_events}) and asks [queue] for the event
    ids each such Keeper's queue holds. [Error] when the record was not read. *)

type t
(** The reading of the last notice that went out. Empty when made: the first
    computation that finds a row gone, or a queue not read, announces. *)

val create : unit -> t

val offer :
  t -> reading -> announce:(unit -> (unit, exn) result) -> Last_announced.outcome
(** Calls [announce] when the reading holds a gone row the baseline does not,
    or when the Keepers whose queue was not read differ from the baseline's:
    the patchbay names those Keepers ([unreadQueues]) and draws no waiting
    count for their cables, and a queue read again draws its rows again.
    The rule is {!Last_announced.offer}'s: the baseline is cleared first and
    set to the reading once the notice is out. Otherwise nothing is sent and
    the baseline takes the reading too, so rows of a removed day drop out.

    A queue that was not read is not an empty queue: its rows count as
    neither held nor gone. *)

val install :
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  unit
(** For each workspace scope, waits for its queue inputs and computes at most
    once a second ({!Server_observation_refresh.install_scoped}).

    A computation runs as pool work: the first after the server starts reads
    every day file of the record. If the record cannot be read, the
    computation fails and the worker retries it with its backoff; no baseline
    changes. *)
