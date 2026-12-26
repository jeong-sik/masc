(** One Keeper that runs in a process of its own, as the server sees it.

    The server starts the process, or takes over the one that a server before
    it started, hands it stimuli and commands, shows what the Keeper publishes,
    runs what the Keeper asks of the server, and starts it again when it ends.
    The process outlives the server: a server that stops leaves it running, and
    the next one connects to it when both speak the same wire. *)

val install
  :  clock:_ Eio.Time.clock
  -> net:_ Eio.Net.t
  -> executable:string
  -> lending:Server_keeper_lending.t
  -> publication_recovery_provider:Keeper_publication_recovery_availability.provider
  -> end_all_but:(keep:(string -> bool) -> unit)
  -> unit
(** Make this server the one that runs Keepers in processes
    ({!Keeper_own_process.install_host}). [executable] is the [masc] binary a
    process runs. The caller holds the workspace's lease, so no other server
    speaks to the processes. [end_all_but] is {!end_all_but} for this server. *)

val end_all_but
  :  sw:Eio.Switch.t
  -> clock:_ Eio.Time.clock
  -> net:_ Eio.Net.t
  -> executable:string
  -> config:Workspace.config
  -> lending:Server_keeper_lending.t
  -> publication_recovery_provider:Keeper_publication_recovery_availability.provider
  -> keep:(string -> bool)
  -> ended:(string -> unit)
  -> unit
(** Ask the processes that an earlier server left behind to end, those of the
    Keepers [keep] names excepted. Returns at once; [ended] runs for each on
    [sw] when it has ended, and only then can the Keeper have a process again. *)

(** {1 One Keeper} *)

type t

val create
  :  executable:string
  -> config:Workspace.config
  -> lending:Server_keeper_lending.t
  -> publication_recovery_provider:Keeper_publication_recovery_availability.provider
  -> keeper_name:string
  -> observed:(Keeper_own_process.observation -> unit)
  -> meta_committed:(unit -> unit)
  -> t

val start : t -> sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> net:_ Eio.Net.t -> unit

val command : t -> 'a Keeper_own_process.command -> ('a, Keeper_own_process.refusal) result
(** A command whose answer was lost with the process is asked again when asking
    twice does no harm, and refused otherwise. *)

val deliver_stimulus : t -> Keeper_stimulus_delivery.t

val observation : t -> Keeper_own_process.observation option
(** What the process last said. [None] while no process has said anything. *)

val pid : t -> int option
(** The process the server speaks to. *)

(** Why this Keeper has no process that works. Each is this Keeper's alone: the
    server tries again, and the others do not notice. *)
type fault =
  | Not_run of string  (** The server may not run this Keeper. *)
  | Lease_refused of Keeper_process_lease.error
  | Not_started of string
  | Not_reached of string  (** A process holds the lease and takes no connection. *)
  | Not_understood of string
  | System of
      { call : string
      ; argument : string
      ; cause : Unix.error
      }
  | Raised of string

val fault_to_string : fault -> string

val fault : t -> fault option
(** The last one, until a process is up again. *)

val stop : t -> unit
(** End the process as a graceful server stop ends a Keeper, and return when it
    has ended. It is not started again. *)
