(** Discover and inspect a keeper's git checkouts inside its sandbox, in a
    single bounded pass.

    For [Endpoint_owned] (Micro_vm and Remote_ssh), checkouts sit exclusively
    on the endpoint (in a guest VM work volume or on a remote machine), and
    the pass runs there.

    For [Shared_mount] (Docker), checkouts sit in a folder of this host that
    the sandbox writes. The pass runs in a read-only container over that
    folder: [git status] starts the programs a repository's own configuration
    names, so this host does not run it there. *)

(** What the endpoint probe learned about a checkout's [origin] remote. *)
type remote_origin =
  | Origin_url of string
  | Origin_not_configured
      (** [git remote get-url origin] exited 2: the repository has no
          [origin] remote. *)
  | Origin_unread
      (** The lookup timed out, git was missing, or it failed otherwise. *)

val target_ref_stale_after_s : int
(** Maximum age of a local target-ref observation before equality with HEAD
    must be reported as stale in both host and endpoint probes. *)

val probe_budget_sec : float
(** How long the probe may run as a whole. Separate from
    {!Repo_git.inspection_timeout_sec}, which budgets git subprocesses on this
    host. The measured basis is written next to the value. *)

val checkout_inspection_sec : float
(** How long the git reads of one checkout may take together, inside the
    probe. Shorter than {!probe_budget_sec}: a checkout past it reports its
    git fields as unread and the other checkouts still report. *)

val inspection_workers : int
(** How many checkouts the probe inspects at a time. *)

val guest_state_timeout_sec : float
(** Budget for each container-runtime read around the probe: guest admission
    before it and the absence check after a failure. *)

(** The budgets {!discover_and_inspect} and {!discover_layout} give each step
    for a caller's [timeout_sec]. *)
type budgets =
  { guest_state_sec : float
      (** Guest admission and the absence check after a failure. *)
  ; payload_sec : float  (** The limit on the probe itself. *)
  ; checkout_sec : float  (** One checkout's git reads, inside the probe. *)
  ; workers : int  (** Checkouts inspected at a time. *)
  }

type inspected_checkout =
  { checkout : Keeper_playground_checkouts.checkout
  ; origin : remote_origin
  ; branch : (string, string) result
  ; head : (string, string) result
  ; dirty : (bool * int, string) result
  ; target_ref : string option
  ; upstream_head : string option
  ; target_ref_last_observed_at_unix : int option
  ; ahead : int option
  ; behind : int option
  }

type found_checkout =
  { place : Keeper_playground_checkouts.checkout
  ; repository : int
      (** The same for the checkouts of one repository: a clone and its
          worktrees. It tells them apart within one layout and means nothing
          else. Read from the files that link a worktree to its repository. *)
  ; lone_state : Repo_git.worktree_state option
      (** What it has checked out, where its repository has no worktree but its
          own and its files say so. [None] where Git has to be asked. A clone
          set to [core.bare] has one too, where Git lists it as bare and
          without its branch. *)
  }

type layout =
  { entries : string list
  ; found : found_checkout list  (** Sorted by [relative_path]. *)
  ; limit : Keeper_playground_checkouts.limit option
      (** Why there can be more checkouts than [found]. *)
  }

val layout_discovery : layout -> Keeper_playground_checkouts.discovery
(** The checkouts of a layout as a walk of this host reports them. *)

val discover_layout :
  ?read_authority:Keeper_sandbox_remote_lane.read_authority ->
  timeout_sec:float -> config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta -> unit ->
  (layout, Keeper_playground_checkouts.scan_error) result
(** Observe immediate entries and checkout locations on the attached endpoint,
    without starting a guest or running git. It walks as the inspection probe
    does and reads as many entries, but names every checkout it finds there.
    Missing/unreachable endpoints and unreadable directories never become an
    empty complete tree. *)

val parse_layout_json : root:string -> string -> (layout, string) result
(** Strict decoder for the discovery-only endpoint response. *)

val parse_probe_json :
  root:string ->
  string ->
  ( (Keeper_playground_checkouts.discovery, Keeper_playground_checkouts.scan_error) result
    * inspected_checkout list
  , string ) result
(** Parse the raw JSON output produced by the remote discovery and inspection
    script. Every field is read by shape: a row, a limit or a [git_link] value
    that does not decode is an [Error] naming the field, never a default.
    Exposed for unit testing. *)

module For_testing : sig
  val probe_script : string
  (** The Python the endpoint runs, so a test can run it on a real tree. *)

  val probe_mode_argv_index : int
  (** Zero-based index of the mode argument (["inspect"] or ["layout"]) in the
      full [python3 -c ...] [argv] passed to the endpoint shim. *)

  val budgets : timeout_sec:float -> budgets
  (** The budgets a probe run with [timeout_sec] uses. *)

  val layout_argv : timeout_sec:float -> string list
  (** What {!discover_layout} runs in the Keeper's tree. *)
end

val discover_and_inspect :
  timeout_sec:float ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  catalog:(Repo_store.catalog, string) result ->
  unit ->
  ( (Keeper_playground_checkouts.discovery, Keeper_playground_checkouts.scan_error) result
    * inspected_checkout list
  , Keeper_playground_checkouts.scan_error ) result
(** Run the discovery and inspection probe in the keeper's sandbox within
    [timeout_sec] and parse the results. The probe inspects
    {!inspection_workers} checkouts at a time, and each checkout's git reads
    share {!checkout_inspection_sec}.

    [Endpoint_owned]: the attached endpoint. Guest admission and the absence
    check after a failure each take {!guest_state_timeout_sec}, not
    [timeout_sec].

    [Shared_mount]: a one-shot container. A tree that holds no checkout is
    answered without one. A container that could not run, or whose image has
    no Python, is [Root_probe_unreachable]. *)
