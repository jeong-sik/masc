(** The Memory writers of the workspaces this process serves
    (RFC librarian-call-only-proposes §8.6, §9.5).

    The server starts one table for its workspace. A Keeper of that
    workspace has a writer while it is in the Keeper registry: nothing here
    starts or stops a writer by name.

    A process that starts no table (a CLI, the TUI) has no writer. {!find}
    says so, and the caller answers that Memory cannot be written here. *)

val start
  :  sw:Eio.Switch.t
  -> ask:(Librarian_ask.input -> Librarian_read_result.t)
  -> ask_room:(Librarian_ask.room_input -> Librarian_room_result.t)
  -> start_turn_log:(string -> (unit, string) result)
  -> config:Workspace.config
  -> Librarian_writers.t
(** The table of [config]'s workspace. Its writers run on [sw], in the
    domain that calls this, and stamp their lines with the wall clock. A
    Keeper's snapshot and commit log are in the workspace's Keeper config
    directory resolved when this table starts. Changing a directory
    alias does not retarget a running table. Start a fresh table to
    use the new location. Its turn log is in the Keeper runtime directory, and the
    content of its turns in its session directories and the workspace's
    chat and external stores. [ask] asks one question: the server passes
    {!Librarian_ask.run} with its own network and clock. [start_turn_log]
    is a Keeper's store start first step, run before every boot of its
    writer: the server passes {!Keeper_turn_log_store_start.run}. The turn
    log's own modules call this one, so the step comes in from the caller.

    The table holds no declaration until {!follow_declaration} sends one,
    so its writers do not ask before then. The table is gone when [sw]
    ends. Starting a workspace again replaces its table. *)

val find : base_path:string -> Librarian_writers.t option
(** The table {!start} made for the workspace. [None]: this process started
    none for it. Can be called from any domain. *)

(** What a Keeper's turn asks of its writer, by the Keeper's name
    ({!Librarian_writers}). *)
type for_turns =
  { prepare_view : string -> unit
  ; view :
      string
      -> ( Librarian_writer.view
         , [ `Booting | `Stopped of Librarian_store.stop | `No_writer ] )
         result
  ; turn_closed : string -> unit
  }

val for_turns : base_path:string -> for_turns option
(** The workspace's writers: this process's table, or the server's in a Keeper's
    own process. [None]: this process reaches none. *)

val ask_the_server : for_turns -> unit
(** Said once by a Keeper's own process, before the first turn. *)

type binding = private
  { keepers_dir : string
  ; table : Librarian_writers.t option
  ; instance_id : string option  (** Distinguish cached reports across starts at the same path. *)
  }

val binding : base_path:string -> binding
(** Capture the directory and writer table together. A caller must use
    these for the whole operation, including any derived receipt.
    [None] leaves standalone reads and source writes at the configured
    directory. It cannot grant an ordinary write. *)

val watch_installed : base_path:string -> unit -> binding option
(** Prepare a lookup at subscription time. The thunk takes one registry
    sample without resolving paths or touching the filesystem, even when
    there is no installed table. *)

val current : base_path:string -> binding -> bool
(** Sample both parts again after a potentially suspending read. This
    compares endpoints and does not lock the registry. *)

val registered : base_path:string -> string list
(** The Keepers the workspace's registry holds. {!pulse} gives the
    operator's a writer (RFC librarian-call-only-proposes §8.6). *)

val pulse : base_path:string -> unit
(** One pulse for the workspace's table: every {!registered} Keeper of the
    operator's has its writer and is told to look again, and the writer of a
    Keeper that left the registry is retired (§9.5). The maintenance tick of
    every server calls it. A reader whose question got no answer rests until
    something asks it again (§7.5), and only the pulse comes regularly.

    A person's Keeper is left out: a writer asks with the operator's
    accounts, and §8.6 gives such a Keeper none. The end of its turn still
    makes one. While the records that say whose a Keeper is cannot be read,
    no Keeper is told. With no table there is nothing to tell. *)

val follow_declaration
  :  sw:Eio.Switch.t
  -> prompt:string
  -> answer_schemas:Librarian_memory_lane.answer_schemas
  -> Librarian_writers.t
  -> unit
(** Sends the table the [librarian_memory] lane value now, and again after
    every publication of the runtime table or of the lane in the
    Exact-output registry (§9.5). One fiber on [sw] waits for both signals:
    each sees a change the other does not.

    - The value is {!Librarian_memory_lane.resolve} with [prompt] and
      [answer_schemas], under the registry published at the signal.
    - A registry that is being replaced ([Publication_busy]) sends nothing:
      the lane's signal comes when the replacement ends.
    - No registry, or a lane with no value, sends [None], and the reason
      goes to the log. *)
