(** The last commits of one Keeper's memory journal, as the REST and the
    GraphQL answers both show them. *)

type dropped_fact =
  { memory_id : string
  ; reason : string
  }

type change =
  { added : Keeper_memory_os_types.fact list
  ; removed : Keeper_memory_os_types.fact list
  ; retained : int option
      (** Ordinary facts held after the change. [None] when the snapshot that
          anchors the count cannot be read or contradicts the journal. *)
  ; invalidated : Keeper_memory_os_current.support_invalidation list
  }

type commit =
  { recorded_at : float
  ; revision : int
  ; source : Keeper_memory_os_current.source
  ; change : change
  ; dropped : dropped_fact list
      (** Facts that left with a written reason: dropped, retracted or molted. *)
  }

type entry =
  { structural_id : string
      (** Names the line by Keeper and byte offset, so it stays the same
          whether or not the line can be decoded. *)
  ; row : (commit, string) result
      (** [Error] is why this build cannot decode the line. *)
  }

type t =
  { keeper : string
  ; entries : entry list
  ; undecodable_lines : int
      (** Reported beside the entries: a journal this build cannot fully read
          is a different observation from a shorter one. *)
  ; activity : Keeper_memory_activity.t option
  }

val default_limit : int

val read
  :  config:Workspace.config
  -> keeper:string
  -> limit:int
  -> with_activity:bool
  -> (t, string) result
(** The last [limit] lines, clamped to 1–500, oldest first. [with_activity]
    also projects them into memory changes, which reads the absorption
    archive. [Error] is a journal that exists and cannot be read, which is
    not an empty one. *)

val to_json : t -> Yojson.Safe.t
(** Carries [activity] only when the read projected one. *)

val read_error_to_json : keeper:string -> string -> Yojson.Safe.t
