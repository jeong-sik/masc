(** Preparation to stop the workspace server that the kernel names as lease
    owner and port announcer. Nothing here starts a process or forces one down. *)
type t

(** {1 Who holds a workspace, as the kernel says} *)

type server_listener
(** Proof that one kernel read named the process that holds the lease of a
    BasePath as the holder of the announcement byte of a port
    ({!Server_startup_takeover.account_server_port_holder}). Only {!owner} makes
    one ({!owner_without_making} hands its answer on; {!For_testing.owner}
    answers with the bare pid), so a function that takes one cannot be reached
    with a port that was merely asked about or that merely answered over HTTP.
    Every send of a local-operator credential that takes one calls {!confirm}
    right before it. *)

val listener_pid : server_listener -> int
val listener_port : server_listener -> int
val listener_base_path : server_listener -> string
(** The BasePath the lease was read for, as the caller gave it. *)

type 'here kernel_owner =
  | Server_here of 'here
      (** The owner holds the announcement byte of the port asked about. In an
          {!owner} the payload is the {!server_listener}. *)
  | Server_elsewhere of { pid : int; port : int }
      (** The owner announces [port] on the announcement file, not the port
          asked about. *)
  | Owner_unannounced of { pid : int }
      (** A process holds the lease, and the kernel shows no announcement of
          it. The kernel does not say which of these five it is: a server still
          booting before its bind, a server that shuts down (it withdraws the
          announcement when its listener closes, before it lets go of the
          lease), an owner that announces another port hidden from the
          whole-file read by the lock of another process, a server that listens
          on an address [127.0.0.1] does not reach and so never announces, or a
          server older than the announcement. *)
  | Unowned  (** Nothing holds the lease. *)

type owner = server_listener kernel_owner

val owner :
  run_dir:string -> base_path:string -> port:int ->
  (owner, Server_startup_takeover.owner_capture_error) result
(** One read of the pid of the lease owner
    ({!Server_startup_takeover.existing_owner_pid}), compared with the holder of
    the announcement byte of [port]
    ({!Server_startup_takeover.account_server_port_holder}), falling back to the
    whole-file read ({!Server_startup_takeover.account_server_announcement})
    only to name another port. *)

val owner_without_making :
  Host_config.base_path_lease_root -> base_path:string -> port:int ->
  (owner, Server_startup_takeover.owner_capture_error) result
(** {!Server_startup_takeover.lease_file_present} first: [Ok Unowned] when
    the lease file was never made, and then nothing is made, not the run
    directory either. Otherwise {!Server_startup_takeover.lease_run_dir} and
    {!owner}. *)

type departure =
  | Announcement_withdrawn of { pid : int }
      (** The same process still holds the lease and announces no port any
          more: the server closed its listener, as it does when it shuts
          down. *)
  | Owner_now of owner  (** The kernel now names something else. *)
  | Owner_unreadable of Server_startup_takeover.owner_capture_error

val confirm : server_listener -> (unit, departure) result
(** {!owner} again for the same run directory, BasePath and port. [Ok ()]
    only when the answer is [Server_here] with the same pid. *)

val lease_directory : Host_config.base_path_lease_root -> base_path:string -> string
(** The directory the lease of [base_path] is looked for in, as a name to
    show: [<base_path>/.masc-owner], or the directory
    [MASC_BASE_PATH_LEASE_DIR] names. Nothing is read or made. *)

val owner_sentence : lease_dir:string -> base_path:string -> port:int -> owner -> string
(** What a command tells the operator about each answer of {!owner}, for
    [base_path] asked about on [port]. *)

val departure_sentence : server_listener -> departure -> string
(** What a command tells the operator when {!confirm} refused the server it
    had been given. *)

val compact_health_version : string -> string option
(** The [version] of a compact [/health] body: one object with unique keys
    and a non-empty string ["version"]. *)

(** {1 Stopping a running workspace server} *)

type error =
  | Invalid_health  (** The port gave no compact [/health] version. *)
  | Sign_in_failed
      (** The local sign-in of this command failed or left no credential it
          could read. Nothing was sent to the running server. *)
  | Admin_required
      (** The running server answered 401 or 403 to the local operator session
          credential that this command read for the workspace. *)
  | Server_starting
      (** [/health/ready] of the running server says it is not ready yet. It
          was not asked about the credential. *)
  | Admin_check_unanswered
      (** The running server gave no verdict on the credential: another
          status than 200, 401 or 403, or no answer. *)
  | Owner_unavailable
      (** The lease owner could not be captured for the stop: the lease was
          refused, or the system gives no handle on the process. *)
  | Incumbent_changed
      (** The server answers another version, the lease owner is not the
          server of the port, or the kernel named [listener] again after the
          capture of the stop found another process. *)
  | Not_confirmed of { listener : server_listener; departure : departure }
      (** {!confirm} refused [listener] right before a step of the stop, or
          the capture of the stop found nobody or another process where the
          kernel had named [listener]. *)
  | Already_requested | Closed | Port_unavailable

val authorize_initial :
  clock:[> float Eio.Time.clock_ty] Eio.Resource.t -> server_listener ->
  expected_version:string -> login:(unit -> bool) -> (unit, error) result
(** In order: {!confirm}, compact [GET /health] matching [expected_version],
    then [login ()]. *)

val prepare :
  sw:Eio.Switch.t -> clock:[> float Eio.Time.clock_ty] Eio.Resource.t ->
  listener:server_listener -> cookie:Authz_browser_session.Cookie.t -> (t, error) result
(** Prepares the stop of the workspace server using the local-operator Admin
    session [cookie] on [GET /api/v1/runtime/config/raw], confirming the kernel
    listener before sending credentials and capturing the lease owner handle. *)

val request_termination : t -> (unit, error) result
(** Re-checks readiness, {!confirm}, and Admin access, then sends an
    identity-bound SIGTERM through the captured handle. *)

val close : t -> unit
val suggest_loopback_port : unit -> (int, error) result
(** OS-selected candidate, not a reserved port. Recheck conflicts at startup. *)

type http_answer = (int * string, string) result
(** One loopback GET as {!Masc_http_client.get_sync} hands it over: the status
    and the body, or why no answer came. *)

module For_testing : sig
  val owner :
    lease_owner:(unit -> (int, Server_startup_takeover.owner_capture_error) result) ->
    account_holder:(unit -> (int option, Server_startup_takeover.base_path_lock_rejection) result) ->
    account_seen:
      (unit ->
       ( Server_startup_takeover.account_server_announcement option
       , Server_startup_takeover.base_path_lock_rejection ) result) ->
    port:int ->
    (int kernel_owner, Server_startup_takeover.owner_capture_error) result

  val authorize_initial :
    confirm:(unit -> (unit, error) result) -> version:(unit -> string option) ->
    expected_version:string -> login:(unit -> bool) -> (unit, error) result

  val prepare : sw:Eio.Switch.t ->
    capture:(unit -> (((unit -> (unit, error) result) * (unit -> unit)), error) result) ->
    confirm:(unit -> (unit, error) result) ->
    readiness:(unit -> http_answer) -> access:(unit -> http_answer) ->
    (t, error) result
end

type replacement_readiness = Owner_draining | Port_busy | Replacement_can_start
type termination_outcome =
  | Not_requested of error
  | Requested of (replacement_readiness, error) result

val request_termination_and_observe :
  t -> observe:(unit -> (replacement_readiness, error) result) -> termination_outcome

val replacement_readiness :
  run_dir:string -> base_path:string -> port:int -> (replacement_readiness, error) result

type account_stop_refusal =
  | Stop_owner_unverified of Server_startup_takeover.owner_capture_error
      (** No handle on the lease owner to signal, with what the lease or the
          kernel gave instead: nobody holds the lease, the lease or the
          announcement of the port could not be read, or the system gives no
          handle on the process. *)
  | Stop_server_changed
      (** The lease owner is not [expected_pid], does not hold the
          announcement byte of [port], or changed between the capture and the
          signal. *)

val account_stop_refusal_to_string : account_stop_refusal -> string
(** Why the stop request was not sent, as a clause for the sentence of a
    command. *)

val stop_account_server :
  ?expected_pid:int -> run_dir:string -> base_path:string -> port:int -> unit ->
  (unit, account_stop_refusal) result
(** Asks the workspace server to stop using host-UID kernel lease + port
    announcement authority: one SIGTERM to the lease owner that holds the
    announcement byte of [port], through a handle on that process
    ({!Owner_process_identity.request_termination}). [Ok ()] means asked, not
    exited. On a refusal no signal reached a process. *)

type readiness_answer =
  | Answered_ready
  | Not_ready

type replacement_sighting =
  | Replacement_serves
  | Another_process_announces of { pid : int }
  | Nobody_announces
  | Announcement_unreadable of Server_startup_takeover.base_path_lock_rejection
  | No_ready_answer

val replacement_sighting :
  child_pid:int ->
  readiness_answer ->
  port_holder:(unit -> (int option, Server_startup_takeover.base_path_lock_rejection) result) ->
  replacement_sighting
