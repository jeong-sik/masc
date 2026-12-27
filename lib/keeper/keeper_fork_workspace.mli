(** The server switch owns a single scheduler per canonical workspace.
    Startup reserves ownership before recovery can see a previous writer. *)
type claim = unit -> (Keeper_fork_runner.t option, string) result
type offer = runner:Keeper_fork_runner.t -> keeper:string -> event:string -> claim

val start :
  ?offer:offer -> ?changed:(keeper:string -> unit) -> ?released:(keeper:string -> unit) ->
  sw:Eio.Switch.t -> base_path:string -> prepare:(unit -> (Keeper_fork_store.t, string) result) ->
  Keeper_fork_runner.hooks -> (Keeper_fork_runner.t, string) result

(** Preparation may reap abandoned files. Only the caller that first
    reserved the workspace runs it. A failed preparation releases the key. *)

val offer_panel : base_path:string -> keeper:string -> event:string -> claim
(** Run the read-only preflight before acquiring queue locks. The returned
    claim runs only for an unseen event under the durable intake fence.
    Pulse the returned runner after releasing the locks. *)

val panel_claimed : base_path:string -> keeper:string -> event:string -> (bool, string) result
(** Blocking event ownership read. Safe before server installation and
    after shutdown, including when the route is currently disabled. *)

val open_panels : base_path:string -> (string list, string) result
(** {!Keeper_fork_store.open_panels} of the workspace, read as
    {!panel_claimed} is. *)

val owner_changed : base_path:string -> unit
(** Non-yielding readiness hint. Takes the registry's canonical base path. *)

val find : base_path:string -> Keeper_fork_runner.t option
(** Tools and queue readers borrow the installed scheduler. They cannot
    create another SQLite writer or initiate crash recovery. *)

val may_open_alone : Keeper_meta_contract.keeper_meta -> bool
(** A fork alone needs either reactive or spontaneous turn authority. *)

val may_wake :
  base_path:string -> keeper:string -> trace:string -> enabled:bool ->
  Keeper_event_queue.stimulus -> bool
(** A disabled fork or one known to be missing or addressed elsewhere cannot occupy a
    Patchbay group member. Unknown storage state remains potentially busy.
    This is an observation only, never an acknowledgement. *)

type joined =
  { pocket : Yojson.Safe.t
  ; made_in : Ids.Turn_ref.t option list  (** {!Keeper_fork_join.made_in} *)
  }

val read_pocket :
  config:Workspace.config -> keeper:string -> trace:string -> post_id:string ->
  Keeper_event_queue.fork_completion -> (joined, string) result
(** Look up an immutable result in this workspace and project it against
    the current execution basis. Read failure leaves the stimulus pending. *)
