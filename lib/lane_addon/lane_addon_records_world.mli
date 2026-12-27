(** Collections where each member changes independently. A read position
    records the revisions or snapshots already covered by a delivered page. *)

type audience = Shared | Private | Both
type source = Artifacts of audience | Tasks | Goals | World_memory
type start = From_beginning | After of string | Since of float
type error = Invalid_cursor | Unreadable of string
type position

type reading = {
  initial : position;
  items : (position * (Yojson.Safe.t, string) result) Seq.t;
}

val read :
  config:Workspace.config -> store:Lane_addon_store.t -> source_id:string ->
  source:source -> start:start -> (reading, error) result
(** [items] loads publication bodies on demand and pins each selection
    to the granted sharing state. Read this sequence on the I/O thread. *)

val keep : store:Lane_addon_store.t -> position -> (string, string) result
(** Retain just the position of the last item that fit. Use [initial]
    when the page is empty, including when a first read skips older rows.
    A Task, Goal or World Memory cursor can share a full map with other pages under
    the same grant. Resuming one reads at most one such map. *)
