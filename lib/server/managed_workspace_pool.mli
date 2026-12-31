(** The CLI and the web console both change the managed pool through this
    selection. A successful worker check alone does not publish a default. *)

type local_endpoint = private
  { name : string
  ; user : string
  ; port : int
  ; pin : string
  }
(** A loopback SSH declaration. Only the host helper can establish that
    it belongs to a running local Lima instance and check the pinned key. *)

type worker_record
(** The existing managed worker record, its absence, or an unsafe read.
    Web operations carry this precondition all the way to the worker lock. *)

type worker_memory =
  | Declared of Keeper_microvm_guest_size.memory
      (** The workspace's runtime.toml names it. An existing worker follows it. *)
  | For_a_new_worker of Keeper_microvm_guest_size.memory
      (** The build's default. A worker that exists keeps the size it has. *)

type selection = private
  { pool : Runtime_config_text.workspace_pool
  ; marker : Fs_compat.owned_regular_file_snapshot option
  ; local_endpoints : local_endpoint list
  ; managed_endpoint : Exec_ssh_endpoint.t option
  ; worker_record : worker_record
  ; worker_memory : (worker_memory, string) result
      (** [Error] names the key and what is wrong with its value. It stops only
          the operations that would size a worker, not status or opting out. *)
  }

val read : base_path:string -> (selection, string) result
(** [marker] is absent if the operator has no explicit opt-out file. *)

val resume_port : base_path:string -> (int option, string) result
(** [Some port] requires a local worker record and the matching managed
    endpoint layout. The installer verifies the record, worker and port
    before resuming. Opting out for new Keepers preserves existing guests. *)

val revision : selection -> string
(** Compare the displayed choice, managed worker identity and any concurrent
    opt-out, independently of unrelated sections of runtime.toml. It leaves
    out [internet], so an open terminal stays while the operator turns it. *)

val internet : selection -> bool
(** Whether the managed pool's guests may reach the internet. *)

val expected_port : selection -> int
(** Zero only if no managed endpoint was selected. *)

type change = Enable_verified of int | Disable | Internet of bool

val change :
  base_path:string ->
  expected:selection ->
  publish:(edit:(string -> (string, string) result) -> (unit, string) result) ->
  change -> (unit, string) result
(** Recheck the preference under the CLI's lock and the endpoint under the
    runtime writer lock. Preserve existing assignments and independently managed defaults. *)

val disable_current :
  base_path:string ->
  publish:(edit:(string -> (string, string) result) -> (unit, string) result) ->
  (unit, string) result
(** An explicit CLI opt-out applies to the current managed endpoint under the
    lock, including a first installation completed while the CLI was waiting. *)

type web_task =
  | Check_guest  (** It also tells the worker the saved internet switch. *)
  | Replace_shim | Replace_worker
  | Turn_internet of bool
      (** For every guest of a running worker. An open connection ends before
          [Turn_internet false] succeeds. *)
type helper =
  | Prepare | Resume | Inspect | Console of web_task * worker_record
  | Terminal of { worker : string; keeper : string; generation : string; record : worker_record }

val with_command :
  base_path:string -> expected_port:int -> helper ->
  (string list -> ('a, string) result) -> ('a, string) result
(** Use only the helper embedded in the running binary. [Inspect] cannot
    start the Linux worker or allocate a guest. [Terminal] requires an
    existing worker record and pins a single running guest generation. *)

val receipt : string -> (int, string) result
(** Read the SSH port proved by the worker installation. *)
