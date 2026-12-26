(** Settle, at boot, every durable per-keeper store this build cannot decode:
    refuse to start, or move the file aside once.

    A schema hard cut is finished only when the old state is gone. Without a
    boot step the cut surfaced per keeper, hours after the restart, on
    whichever read or write happened first: 2026-09-01 six keepers' memory
    snapshots (one for 27 hours, because only a write moved the file aside
    and that keeper did not write), 2026-09-02 five keeper metas. Running the
    decoders once here, before any keeper loop starts, makes the first boot
    the whole event.

    Moving a store aside changes what its keeper remembers, so the operator
    decides. [examine] reads and renames nothing; [admit] says
    whether boot may go on; [quarantine] moves aside what [examine] found,
    only after the operator accepted it with [--accept-store-quarantine]. On
    2026-09-05 a build started from a shell, outside the deploy preflight,
    moved 15 memory snapshots aside and the keepers started empty; the
    preflight would have refused those files.

    Which stores boot reads, and what it does when one does not decode, is
    {!Keeper_durable_store.reader}. The deploy preflight reads the same list,
    so a store cannot be known to one and missing from the other. Keeper
    meta ([<masc>/keepers/<name>.json]) and the current Memory OS snapshot
    ([config/keepers/<name>.memory-current.json]) are [Refuse_boot]: without
    them a keeper starts as another keeper or with empty memory, and
    overwrites what it lost. The official-client session bindings
    ([<masc>/keepers/<name>/official-client-runtime/session.json] and its
    retained [runtimes/*.json] copies) are [Refuse_boot] too: while any does
    not decode, turns of that keeper on the affected runtime fail (#38986,
    #53754); moved aside under the store lock, the next claim starts a new
    vendor session. The event queue
    ([<masc>/keepers/<name>/event-queue-v*.json] and its transition WAL) is
    [Refuse_boot] as well: while it does not decode, the keeper does not
    register and takes no turn; the row names the file that failed, and the
    snapshot and the WAL move aside together under the queue owner lock,
    the WAL first. The goal store ([goals.json]) is

    [Degrade_typed]: every goal writer refuses an unreadable store and no
    reader turns it into an empty goal list, so keepers run on tasks, board
    and schedules and nothing overwrites the file. [examine] reads it and
    logs one INFO line when it is unreadable. Boot does not read a
    [Preflight_only] store. {!undecodable} holds only a
    {!Keeper_durable_store.Refusing.t}, so the goal store is never refused,
    never moved aside, and [--accept-store-quarantine] does not reach it. *)

val store_to_string : Keeper_durable_store.Refusing.t -> string

type unread_memory =
  { snapshot_sha256 : string
      (** Of the bytes [examine] read. [quarantine] moves no others. *)
  ; after : Librarian_store.after_quarantine
      (** What the Keeper's Memory would do if the snapshot were set aside
          now. *)
  }

type undecodable =
  { store : Keeper_durable_store.Refusing.t
  ; keeper : string
  ; path : string
  ; rejection : string
  ; memory : unread_memory option
      (** [Some] for a Memory snapshot, [None] for every other store. *)
  }

type discovery_failure =
  { store : Keeper_durable_store.Refusing.t
  ; path : string
  ; rejection : string
  }

type failure =
  { store : Keeper_durable_store.Refusing.t
  ; keeper : string
  ; path : string
  ; error : string
  }

type refusal =
  | Undecodable of undecodable
  | Unreadable of failure
  | Discovery_failed of discovery_failure
  | Quarantine_failed of failure

type examination =
  { readable : int
  ; undecodable : undecodable list
  ; unreadable : failure list
  ; discovery_failures : discovery_failure list
  }

val examine : Workspace.config -> examination
(** Decode every file of each [Refuse_boot] store with this build, and read
    the [Degrade_typed] store once. [Preflight_only] stores are not read.
    No file is created, renamed or written; concurrent changes can still
    change a later answer. Keeper metadata, Memory and official-client session I/O failures
    are [unreadable], as are event-queue operational read, owner, coherence,
    missing-state and cleanup failures. Invalid JSON or rejected content is
    [undecodable]; an observed queue quarantine journal also remains there
    for explicit validated resume. These lists count
    per-keeper files only.

    The goal store is read through [Goal_store.load_source]. When it is
    [Unavailable], [examine] logs one INFO line
    ([Goal_store.unavailable_to_string]); otherwise it logs nothing about
    it. Every call logs that line again, so boot calls [examine] once and
    the line count equals the boot count. *)

val examine_refusing_stores : base_path:string -> examination
(** Read only the stores whose policy can refuse boot. [base_path] is the
    canonical workspace path selected for the replacement. No config,
    backend, workspace lease or store is created. Use with [admit] for a
    live observation before requesting shutdown. Boot rechecks after it
    takes ownership. *)

val admit
  :  accept_quarantine:bool
  -> examination
  -> (examination, refusal list) result
(** Whether boot may go on. [Ok] when nothing is undecodable, or the operator
    accepted the quarantine. Unreadable files and discovery failures always
    refuse boot, including when quarantine was accepted.
    [Error] names every store boot refuses to move;
    the files stay where they are. *)

val accept_quarantine_flag : string
(** The name of the flag by which an operator accepts quarantine, without its
    dashes, as [masc start] and [masc restart] declare it. *)

val accept_quarantine_argument : string
(** {!accept_quarantine_flag} as it stands on a command line and in the
    refusal that offers it. *)

val validate_stores_command : string
(** The store audit as an operator types it on an installation: the helper's
    installed name and its [validate-stores] subcommand. *)

val refusal_to_string : refusal list -> string
(** The boot refusal: one line per store (kind, keeper, path, rejection, and
    for a Memory snapshot what quarantine would do to that Keeper) and
    the required repair or quarantine action. File I/O failures, failed
    inventory reads and failed quarantine moves cannot be bypassed with
    the quarantine flag. When the refusal offers the flag, it also names,
    by the names {!validate_stores_command} prints, the
    [Refuse_boot] stores the flag moves, and the [Preflight_only] stores and
    {!Lane_addon_store_preflight.Store.all} it leaves in place for
    [validate-stores] to read. *)

val quarantine_offered : refusal list -> bool
(** Whether {!accept_quarantine_argument} gets past this refusal: every entry
    is a file this build cannot decode. A file I/O failure, a failed
    inventory read or a failed move refuses with the flag too.
    [refusal_to_string] takes its guidance from the same judgment, so a
    caller that adds its own way to pass the flag offers it for the refusals
    that name it. *)

val accepted_quarantine : examination -> (string option, refusal list) result
(** For a caller that holds the operator's acceptance before boot runs:
    [admit ~accept_quarantine:true], and what an admitted boot then moves.
    [Error] is the refusal that stands with the flag too. [Ok None] when
    every store reads. [Ok (Some text)] names the files boot moves aside as
    this examination stands, one line each as [refusal_to_string] prints
    them, then what the flag moves and what it leaves. Boot examines again
    under the workspace lease, so what it moves can differ. *)

type quarantined =
  { store : Keeper_durable_store.Refusing.t
  ; keeper : string
  ; path : string
  ; rejected_path : string  (** Where [path] went. *)
  ; moved_with : (string * string) option
      (** The file moved together with [path] and where it went: the other
          file of an event queue's snapshot and WAL pair, when it existed.
          [None] for every other store. *)
  ; memory : Librarian_store.after_quarantine option
      (** What the Keeper's Memory does now, for a Memory snapshot. *)
  ; rejection : string
  }

type report =
  { examined : int
  ; readable : int
  ; quarantined : quarantined list
  ; failed : failure list
      (** File I/O failures and rejected stores that were not moved aside.
          Failed moves are logged at ERROR with their path and error.
          Boot must refuse while any remains,
          even when the operator accepted quarantine. An event queue whose
          move stopped halfway keeps its snapshot and names the WAL already
          moved in [error]. *)
  }

val quarantine : now:float -> Workspace.config -> examination -> report
(** Move every [undecodable] store to [<path>.rejected-<now>] (a suffix is
    added if that name is taken). A Memory snapshot leaves an empty one in its
    place ({!Librarian_store.quarantine}). A journal that did not take it stops
    that Keeper's Memory alone and is no failure here: the row is in
    [quarantined] and the log says so.
    Never raises for a single file; a file that
    cannot be moved lands in [failed]. With nothing undecodable the report
    only counts. Any [unreadable] files remain untouched and are carried
    into [failed], even if a caller did not first call [admit]. *)

val summary : report -> string
(** One line for the boot log. *)

module For_testing : sig
  val record_event_queue_failure :
    keeper:string -> Keeper_event_queue_persistence.read_only_failure ->
    examination -> examination
  (** The production pure mapping from an original classified queue read to
      boot policy. No reader, rendered-message classification or I/O hook. *)
end
