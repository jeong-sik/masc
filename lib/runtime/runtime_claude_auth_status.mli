(** Asks the claude command which account and plan it is signed in with. *)

val login_environment : account_home:string -> (string array, Runtime_claude_error.error) result
(** The environment of the login CLI on [account_home], which the login
    creates the account in. It starts no CLI itself, and no turn or probe runs
    on it: those take an {!authorized_account}. *)

val probe_subscription :
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:Runtime_claude_account.authorized_account ->
  Runtime_claude_command.config ->
  (Runtime_claude_account.subscription, Runtime_claude_error.error) result
(** Measure the official CLI login without submitting a model turn. The child
    receives the same credential-preserving allowlisted environment as [run_turn].
    Its stdout is a private file in the temporary directory, which [cwd]'s
    directory capability opens: one built from [Eio.Stdenv.fs] reaches it.
    [run_turn] probes the same way when it is not given a subscription. *)

val subscription_stderr_limit : int

val subscription_stderr_excerpt : Buffer.t -> string option

val open_stdout_capture : sw:Eio__.Std.Switch.t -> cwd:[> Eio__.Fs.dir_ty ] Eio.Path.t -> Eio__.File.ro_ty Eio__.Std.r * Eio__.File.rw_ty Eio__.Resource.t
