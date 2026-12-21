(** The runner that answers a Keeper's Slack guests from its guest inbox (RFC
    a-keeper-answers-its-slack-guests §3.2, §3.3, §3.6).

    The gateway writes a guest's message to the Keeper's inbox
    ({!Keeper_slack_guest_inbox}) and wakes the runner
    {!Server_slack_in_process_gateway.guest_runner} names. The runner drains
    that inbox: it claims the next message a
    conversation may take and runs it ({!Server_slack_guest_message.process}),
    and claims again until nothing is left to claim, so a drain neither loops
    on a timer nor waits on one. A message that raises has its exit row; the
    exception is logged with the Keeper name and the drain goes on.

    One process runs one runner, with one run id ({!Keeper_slack_guest_inbox_line.Run_id.fresh})
    and one [Eio.Semaphore] of [[slack_guests] max_concurrent_walks] slots:
    a message is claimed only once a slot is free and holds it until the
    message is closed. Two drains of one Keeper may run at once; the inbox
    gives a conversation's next message only after the one before it is
    [answered] or [failed], so they never run one conversation together. *)

type t

(** A runner of [run_id] on [sw], with [max_concurrent_walks] slots, over
    the inboxes under [base_path]. [config_dir] is where the walks' official
    clients keep their folders, for the start-up sweep. *)
val create
  :  sw:Eio.Switch.t
  -> base_path:string
  -> config_dir:string option
  -> run_id:Keeper_slack_guest_inbox_line.Run_id.t
  -> max_concurrent_walks:int
  -> Server_slack_guest_message.deps
  -> t

(** Forks a drain of the inbox of [engine_name] on the runner's switch and
    returns at once. Before opening the inbox or taking a slot, the drain
    waits for this Keeper's Slack app to finish discovery and verification.
    An unavailable app leaves the inbox untouched for a later wake.
    The first drain of an inbox in this run first removes
    what stopped walks left ({!Keeper_slack_guest_walk.sweep_leftovers}),
    then starts the inbox for this run ({!Keeper_slack_guest_inbox.on_start})
    and tells each guest whose message acted before the restart that the
    Keeper cannot answer now; a later wake does neither again. A failure to
    start the inbox is logged with the Keeper name and the drain stops. *)
val wake : t -> engine_name:string -> unit

(** The Keepers under [base_path] whose runtime folder holds a guest
    folder, in name order, and the Keepers whose folders could not be read,
    with why. Only a directory under the Keepers' runtime folder is a
    Keeper's folder: a file beside them, such as [<keeper>.json], is
    neither. [Error] when the runtime folder itself cannot be listed. *)
type guest_folders =
  { with_guests : string list
  ; unreadable : (string * string) list
  }

val guest_folders : base_path:string -> (guest_folders, string) result

(** Wakes every Keeper {!guest_folders} names, so what a previous run left
    is closed or claimed again, and logs each unreadable one. Returns at
    once. *)
val wake_existing : t -> unit

(** The server's runner: the sender gate's judgment and the host
    ({!Server_slack_guest_host}), real walks, the gateway's
    {!Server_slack_in_process_gateway.send_reply} and
    {!Server_slack_in_process_gateway.send_ephemeral}, and the run id made
    here. Only once it is made is {!Server_slack_in_process_gateway.guest_runner}
    [Running] {!wake}, until [sw] ends; a start that raises first, such as
    on a [[slack_guests] max_concurrent_walks] that does not read, leaves it
    [Not_running]. Then {!wake_existing}. Call it before the gateway
    starts. *)
val start : sw:Eio.Switch.t -> env:Eio_unix.Stdenv.base -> state:Mcp_server.server_state -> unit
