(** Opens an ego browser Space for a caller by name, waits for it to serve, and removes it when the caller is done. *)

type opened_ego_space = private { ego_service : Lane_addon_browser_service.browser_service; attached : bool; ego_profile : string option }
(** The installation that serves an ego Space a caller asked for. [attached]
    says this call attached it; otherwise an installation that declares the
    Space was already there. *)

type ego_space_error = Ego_space_not_started of Lane_addon_operation.error | Ego_space_start_failed of string
(** [Ego_space_not_started] is a call that changed nothing a caller could
    use: the request was refused, or the runtime could not attach.
    [Ego_space_start_failed] is a call that started an installation, or
    stopped one that served or was about to, and has no serving one to
    answer; ego may have made the Space before its worker failed.

    The text is what any caller may read. Why an installation failed, was
    not attached or was not removed holds host facts (paths, worker errors)
    that are the operator's ({!Lane_addon_unready.message}); it goes to the
    server log under the instance the text names. *)

val open_ego_space :
  replacing:string option -> config:Workspace.config -> access:Lane_addon_sources.access ->
  name:string -> profile:string option -> (opened_ego_space, ego_space_error) result
(** Trusted host boundary, not a Keeper tool
    (RFC-browser-ego-spaces 4.3). Attaches one more installation of the ego
    package, with the binding [space = { name, profile }], and returns once
    its worker serves, or with an error once the installation is known not
    to serve. What the call attached and cannot answer for is detached, and
    its cleanup awaited, before the error returns. [access] is a Keeper or
    the operator. The caller's cancellation reaches the wait.

    The package, and so the command that starts on the host, comes from an
    ego installation the operator attached whose worker runs, never from one
    opened here; only the Space name and the Profile id come from the
    caller. Without a [profile] the Space is opened in the Profile the
    operator's ego Spaces are declared in, when the installations this
    caller reads declare exactly one; otherwise the request is refused,
    naming the Profiles declared. [ego_profile] is the Profile the answered
    installation's Space is declared in. The new installation has no declaration, reads as [access]
    and is read by whoever reads the installation its package came from.
    Nothing is started while an ego installation the operator attached is
    failed and stays so: the host refuses every ego command until it is
    replaced, this Space's too.

    With several browser sources, a name that an installation declares stays
    with that installation's browser. A new name opens in the first source,
    in [Browser_lane.Backend.all]'s order, that has an installation of the
    operator's which serves or may serve, so a Space opens in ego lite while
    masc's own browser has none. A [profile] that masc's own browser does not
    have is one of ego lite's, and the Space opens there; where ego lite has no
    installation, the refusal says which Profile masc's own browser has. The rules here are applied to that one
    source's installations.

    One name is one installation. Calls are served one at a time under the
    lock every Attach and Detach holds, so a second call for a name finds the
    first one's installation and waits for the same start. The lock is released
    before that wait, and before the wait for an installation that is being
    replaced to be cleaned up; the name is then looked for again.
    - An installation that declares the name in the same Profile and serves,
      comes up, or observes again after a failure a command reported is
      returned with [attached = false] once it serves. It is never replaced
      while its worker may serve: the caller that asks may not be the one
      that uses it.
    - One that declares it in another Profile is refused: a Space stays in the
      Profile it was made in.
    - One that ended or is being detached is replaced when a caller opened
      it, and refused when the operator attached it. Asking for the Space is
      how a caller replaces its ended installation, as the configuration
      pass replaces a failed declaration.

    A name is not one caller's. Whoever reads the installation and asks for
    its name is answered its connection: the runtime records that a caller
    opened an installation, not which one.
    - One this caller does not read is refused. That the name is taken is
      what ego's own Space list says to every caller.
    - [replacing] names an installation the host found serving no connection:
      its Space was finished or is gone. If it still declares the name it is
      replaced when a caller opened it, and refused when the operator
      attached it.

    An installation opened here is detached when it ends: a start that
    failed, a worker that ended, an observation of its own that failed, or a
    caller that left before its worker served. One left standing would count
    as a live controller nobody can observe and refuse every ego command. A
    failure a command reports while the worker lives, an outcome it could
    not learn, is not an end: the observation that follows it leaves it
    behind, or fails and ends the installation. A worker that never answers
    its start is waited for until the caller is cancelled; the host bounds
    that wait ([Browser_addon_host.open_space]). What a cancelled call
    attached is detached, also when the cancellation arrived after the wait
    was over and only the answer was lost.

    An installation opened here that ended and is still attached, under any
    name, is detached before a worker is started: while it stays the host
    refuses every ego command of the callers that read it. When its cleanup
    cannot be confirmed the call answers that and starts nothing; each later
    call tries the removal again, and the operator can detach it.

    Nothing is stored beyond the installation itself: after a server restart
    the Space is opened again by its name. *)

val await_ego_installations_settled :
  config:Workspace.config -> backends:Browser_lane.Backend.t list -> unit
(** Returns once no installation of these browser sources is coming up,
    observing again after a failure, or being detached. Until then a reading
    of the browser services cannot tell who controls which Space of those
    browsers; the Spaces of another browser are not in doubt for it. An installation a caller opened that ended is detached here when
    its own watcher has not done so yet. An installation that is failed and
    stays is not waited for. The caller's cancellation reaches the wait. *)

val ego_space_declared_by_number : config:Workspace.config -> backend:Browser_lane.Backend.t -> except:string -> int -> bool
(** Whether an installation of this browser source other than [except] is told to serve the
    Space of this number ([agent_space_id], [operator_space_id]), in its
    binding or by [runtime.toml]. Every installation is looked at, whoever
    reads it. The host asks this when a Space is opened by name. An
    installation that declares the same Space by number and is attached
    afterwards is not looked for: the runtime does not know the number of a
    Space opened by name, and the operator who attaches it reads ego's Space
    list, which shows the Space as an agent's. *)

val abandon_ego_space :
  config:Workspace.config -> opened_ego_space -> (bool, Lane_addon_operation.error) result
(** Detaches the installation when a caller opened it, waits for its cleanup
    and answers [true]. An installation the operator attached, and one that
    is gone, is left alone and answers [false]. A caller cancelled before
    the detach began or while this waits leaves the detach to the server, as
    {!discard_ego_space} does. *)

val discard_ego_space : config:Workspace.config -> opened_ego_space -> unit
(** {!abandon_ego_space} for a caller that is leaving: the detach runs on
    the server's own fiber and is not waited for, so it is not cut short by
    the caller's cancellation. A failure is logged. *)
