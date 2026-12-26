(** The workspace's activity events: one JSONL row per event, kept in day files
    under [<masc root>/activity-events/]. *)

include module type of struct
  include Activity_graph_types
end

(** {1 Event emission} *)

val subscribe_written : (base_path:string -> unit) -> (unit -> unit)
(** Observe an event-store write attempt after its file lock is released,
    including a failure after a visible append or sequence update. Carries
    the raw workspace owner only. Callbacks must not block or yield, and
    cannot change the writer's result. The returned removal is idempotent. *)

val failed_write_notifications : unit -> int

val emit :
  Workspace_utils.config ->
  ?actor:entity_ref ->
  ?subject:entity_ref ->
  ?tags:string list ->
  kind:string ->
  payload:Yojson.Safe.t ->
  unit ->
  event
(** Appends a new event to today's day file and returns it.

    One job on a system thread takes the store's file lock, bumps the number
    of the last event and appends the row, so concurrent emits serialize and
    the caller waits once. When that number is gone or is not a number,
    numbering goes on above the stored rows. When it is there and does not
    read, or the rows it has to go on from do not, this raises [Sys_error] and
    writes nothing. Cancelling the caller does not stop a job that has begun:
    its row is written. *)

(** {1 Reading} *)

type newest =
  { events : event list  (** In the order they were written. *)
  ; unreadable_rows : int  (** Rows the read passed that are not an event. *)
  }

val newest :
  Workspace_utils.config ->
  ?since:float ->
  limit:int ->
  keep:(event -> bool) ->
  unit ->
  (newest, Dated_jsonl.read_error) result
(** The newest [limit] events that [keep] accepts, none of them older than
    [since] (Unix seconds).

    The read goes back from the last row and ends at the [limit]th accepted
    event or at the first row older than [since], so its cost follows the
    answer and not the size of the store. Nothing is kept between reads. *)
