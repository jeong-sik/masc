open Lane_addon_types
module Opening = Browser_opening_laws
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

(* RFC-browser-ego-spaces 4.3: a caller of the browser tools opens an ego
   Space by name. The worker that serves it is one more installation of the
   ego package an installation here already runs. The command that starts on
   the host is therefore the one the operator admitted, and the caller supplies
   only the Space name and the Profile id its binding carries, so
   [authorize_execution] is not asked again. *)
(* Every browser source speaks to its Spaces the same way: ego lite, and the
   browser masc runs itself (RFC-browser-of-mascs-own). Each has names, numbers
   and failures of its own, so what is decided here for one source looks at
   that source's installations only. The texts call all of them ego. *)
type opened_ego_space = { ego_service : Lane_addon_browser_service.browser_service; attached : bool; ego_profile : string option }
type ego_space_error = Ego_space_not_started of Lane_addon_operation.error | Ego_space_start_failed of string

(* The Space an ego installation serves, as its worker is told: its own
   binding's, else the one [runtime.toml] declares. A binding's own Space is
   read without that table, so an installation opened by name is found by
   its name whatever the workspace configuration reads as now. *)
let ego_space_of (e : Lane_addon_instance.entry) = match e.Lane_addon_instance.package.worker_service with
  | Lane_addon_types.Mcp_tools -> None
  | Browser_service backend ->
      (match Browser_ego_installation.target e.Lane_addon_instance.binding with
       | Ok (Browser_ego_installation.Installation_space admission) -> Some admission
       | Ok Browser_ego_installation.Workspace_default ->
           (match Lane_addon_worker_backend.browser_source_table (Runtime.browser_configuration ())
                    ~backend (Browser_ego_installation.table backend) with
            | Ok (default : Browser_configuration.live_ego) -> default.space
            | Error (_ : string) -> None)
       | Error (_ : string) -> None)
(* The Profile an ego installation's Space is declared in. One declared by
   its number names none. *)
let declared_profile (e : Lane_addon_instance.entry) = match ego_space_of e with
  | Some (Browser_configuration.Profiled_space declared) -> Some declared.profile_id
  | Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None -> None
let backend_of (e : Lane_addon_instance.entry) = match e.Lane_addon_instance.package.worker_service with
  | Lane_addon_types.Browser_service backend -> Some backend
  | Mcp_tools -> None
let serves backend e = Option.equal ( = ) (backend_of e) (Some backend)

(* Where an installation stands for a caller that wants it to serve.
   [Failed] is two things. A failure a command reports while the worker
   lives, an outcome it could not learn, is followed by an observation
   ([outcome_unknown] asks for it with the failure), and that observation
   leaves the failure behind ([observing]). A start that
   failed, a worker that ended, a run loop that ended, an entry told to stop
   and an observation of the run loop's own that failed are followed by
   nothing: the entry serves again only when someone replaces it or asks it
   to observe. [e.changed] is signalled when the first kind observes again,
   and when either kind ends.
   A package with an action tool has a third way to fail while its worker
   lives: an action whose output was published with unconfirmed durability
   ([perform_action]), which asks for no observation. No ego package has an
   action tool, and this is read for ego installations only. *)
type ('connection, 'reason) standing_of = ('connection, 'reason) Opening.standing =
  | Serving of 'connection
  | Coming_up
  | Recovering of 'reason
  | Ended of 'reason
  | Leaving
  | Removed
type standing = (Lane_addon_instance.owned_connection, Lane_addon_unready.reason) standing_of
let standing (e : Lane_addon_instance.entry) : standing = match Lane_addon_instance.readiness e with
  | Lane_addon_instance.Ready connection -> Serving connection
  | Lane_addon_instance.Unready Lane_addon_unready.Starting -> Coming_up
  | Lane_addon_instance.Unready (Lane_addon_unready.Failed _ as reason) ->
      if e.Lane_addon_instance.running && e.Lane_addon_instance.started && not e.Lane_addon_instance.stopping && not e.Lane_addon_instance.observation_failed
      then Recovering reason else Ended reason
  | Lane_addon_instance.Unready (Lane_addon_unready.Stopping as reason) -> Ended reason
  | Lane_addon_instance.Unready Lane_addon_unready.Detaching -> Leaving
  | Lane_addon_instance.Gone -> Removed
(* Whether an installation failed. A detach keeps the failure until its
   cleanup is done; a detached entry no longer says. *)
let has_failed (e : Lane_addon_instance.entry) = match e.Lane_addon_instance.state with
  | Lifecycle.Failed _ | Lifecycle.Detaching (Some _) -> true
  | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching None | Lifecycle.Detached _ -> false

(* Why something went wrong with an installation a caller opened holds host
   facts (paths, worker errors) that are the operator's to read, and what a
   caller is told travels to its model provider ([Lane_addon_unready.message]).
   The reason goes to the server log; the caller reads that it happened. *)
let operator_reads (e : Lane_addon_instance.entry) ~doing detail =
  Log.Misc.error "Lane Add-on instance %s, an ego Space a caller opened: %s failed: %s"
    e.Lane_addon_instance.instance_id doing detail
let not_removed (e : Lane_addon_instance.entry) ~doing detail =
  operator_reads e ~doing detail;
  Printf.sprintf "ego installation %s was not removed; the operator reads why in the server log and can detach it"
    e.Lane_addon_instance.instance_id

(* Detaches an installation a caller opened and waits for its cleanup, or
   waits for a detach someone else began. [ended_only] leaves alone one that
   serves or may serve again. A failure is logged here; the error is what
   any caller may read.
   An entry another path is already stopping ([Stopping], a cleanup that
   runs) is detached here once more, as the operator's Detach does for a
   worker that ended on its own. That is harmless: [retire_admission] sets
   the flag that is set and cancels again only calls it already cancelled,
   [stop_entry] does nothing while a cleanup runs, and a stop that runs
   twice announces its release once. *)
let retire ~sw m (e : Lane_addon_instance.entry) ~ended_only =
  let detach () = match Lane_addon_attach.detach_entry ~sw m e with
    | Ok (_ : Yojson.Safe.t) -> Ok true
    | Error detail -> Error (not_removed e ~doing:"recording its detach" detail) in
  let* detaching = Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () -> match standing e with
    | Removed -> Ok false
    | Leaving -> Ok true
    | Ended _ -> detach ()
    | Serving _ | Coming_up | Recovering _ -> if ended_only then Ok false else detach ()) in
  if not detaching then Ok () else match Lane_addon_instance_record.await_settled e with
    | Ok () -> Ok ()
    | Error detail -> Error (not_removed e ~doing:"its cleanup" detail)

(* Work on an installation a caller opened that outlives the call. It runs
   on the server's root switch, where an exception that escapes would end
   the server, so one is logged. [retire] logs its own failure. *)
let for_caller_opened ~sw (e : Lane_addon_instance.entry) ~doing work =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (match work () with
     | Ok () | Error (_ : string) -> ()
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
         Log.Misc.error "Lane Add-on instance %s, an ego Space a caller opened: %s raised %s"
           e.Lane_addon_instance.instance_id doing (Printexc.to_string exn));
    `Stop_daemon)

(* An installation a caller opened belongs to no declaration: no
   configuration pass replaces it and no operator knows to detach it. One
   that does not serve again still counts as a live controller nobody can
   observe, and that refuses every ego command of every installation
   ([Browser_addon_observation.check_ego_identity]). So it is detached when
   it ends, whenever that is. *)
let retire_when_ended ~sw m (e : Lane_addon_instance.entry) =
  (* An installation whose own observation failed serves again when an
     observation someone asks for succeeds. That may happen while the detach
     waits for the lock; [retire] then leaves it alone, and it is watched on
     until it is gone. A detach that failed is not tried again. *)
  let rec watch () = match standing e with
    | Serving _ | Coming_up | Recovering _ -> Eio.Condition.await_no_mutex e.Lane_addon_instance.changed; watch ()
    | Removed -> Ok ()
    | Ended _ | Leaving ->
        let* () = retire ~sw m e ~ended_only:true in
        watch () in
  for_caller_opened ~sw e ~doing:"the detach after it ended" watch

(* Detaches an installation a caller opened once that caller no longer
   answers for it. The detach runs on the server's switch and is not waited
   for. *)
let detach_for_leaving_caller ~sw m (e : Lane_addon_instance.entry) =
  for_caller_opened ~sw e ~doing:"the detach after its caller left" (fun () ->
    retire ~sw m e ~ended_only:false)
let discard_caller_opened ~sw ~config instance_id =
  Eio.Cancel.protect (fun () -> Eio_context.run_on_owner_domain (fun () ->
    match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
    | None -> ()
    | Some m ->
        (match Hashtbl.find_opt m.Lane_addon_instance.entries instance_id with
         | Some e when e.Lane_addon_instance.caller_opened -> detach_for_leaving_caller ~sw m e
         | Some _ | None -> ())))

(* What the lock decided for a name: an installation to wait for, or one a
   caller opened that goes first. [was_live] says this call stopped an
   installation that served or was about to: from then on a failure is no
   longer one that changed nothing. *)
type ego_space_step =
  | Placed of Lane_addon_instance.entry * bool
  | After of { old : Lane_addon_instance.entry; was_live : bool }

(* An ego installation as the proved rules see it
   (proofs/browser_opening/BrowserOpeningLaws.v). [replacing] names the one
   the host found serving no connection. *)
let known_ego ~access ~replacing (e : Lane_addon_instance.entry) =
  { Opening.itself = e;
    opened_by_a_caller = e.Lane_addon_instance.caller_opened;
    can_be_read = Lane_addon_visibility.can_read access e.Lane_addon_instance.visibility;
    serves_nobody = Option.equal String.equal replacing (Some e.Lane_addon_instance.instance_id);
    stands = standing e;
    space = (match ego_space_of e with
      | Some (Browser_configuration.Profiled_space declared) -> Some (declared.name, declared.profile_id)
      | Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None -> None) }

(* Why no Space is opened, in words any caller may read. That a name is taken
   is no more than ego's own Space list says, which every caller may read
   (RFC-browser-ego-spaces 4.4). An installation the operator attached is the
   operator's to replace: the configuration pass for a declaration, Detach
   for the rest. [passed_over] is the browser the Space would have opened in,
   had the caller asked for no Profile. *)
let why_not_opened ~name ~passed_over why =
  let operators e reason = Printf.sprintf
    "ego Space %S is declared by an installation the operator attached, and it is not serving: %s"
    name (Lane_addon_instance.unready_message e reason) in
  match why with
  | Opening.Of_another_caller _ -> Printf.sprintf
      "ego Space %S is served by an installation this caller cannot use; choose another name" name
  | Opening.In_another_profile (_, profile_id) -> Printf.sprintf
      "ego Space %S is declared in Profile %S, and a Space stays in the Profile it was made in; open it with that Profile or choose another name"
      name profile_id
  | Opening.Operators_serves_nobody _ -> Printf.sprintf
      "ego Space %S is declared by an installation the operator attached, and it lists no connection for it; take_over with lane=live and no clientId has its worker look at the Space again and take it back, or say why not"
      name
  | Opening.Operators_has_ended (e, reason) -> operators e reason
  | Opening.Operators_is_leaving e -> operators e Lane_addon_unready.Detaching
  | Opening.One_has_failed (e, reason) -> Printf.sprintf
      "no ego Space is opened while an ego installation the operator attached is failed, because no ego command is served in the meantime; ask again once it serves or the operator has replaced or detached it: %s"
      (Lane_addon_instance.unready_message e reason)
  | Opening.No_package ->
      (match passed_over with
       | Some Browser_lane.Backend.Masc -> Printf.sprintf
           "only ego lite can have the Profile asked for, and no ego lite installation the operator attached is running; masc's own browser has the one Profile %S, so give that id to open the Space there with the sign-ins of that browser"
           Browser_lane.Backend.masc_profile
       | Some Browser_lane.Backend.Ego | None ->
           "no ego browser installation the operator attached is running, so there is no ego package to open a Space with")
  | Opening.No_profile_is_known ->
      "open_space needs a profile here: no ego Space the operator declared names a browser Profile to open another Space in; give the id of a browser Profile, such as Default; list_spaces on an ego connection lists the ids"
  | Opening.Several_profiles declared -> Printf.sprintf
      "open_space needs a profile here: the ego Spaces the operator declared are in Profiles %s; give the one whose sign-ins this Space should use; list_spaces on an ego connection lists every Profile with its name"
      (String.concat ", " (List.map (Printf.sprintf "%S") (List.sort String.compare declared)))

(* The browser a Space of this name opens in. A name an installation here
   declares stays with its browser. A new one goes to the first source, in
   [Browser_lane.Backend.all]'s order, that can have the Profile asked for and
   has an installation of the operator's that serves or may serve. With none,
   ego's refusal says what is missing. *)
let browser_for ~name ~profile entries =
  let first holds = List.find_opt (fun backend ->
    List.exists (fun e -> serves backend e && holds backend e) entries) Browser_lane.Backend.all in
  let declares (_ : Browser_lane.Backend.t) e = match ego_space_of e with
    | Some (Browser_configuration.Profiled_space declared) -> String.equal declared.name name
    | Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None -> false in
  let can_open_it backend (e : Lane_addon_instance.entry) =
    Option.fold profile ~none:true ~some:(Browser_lane.Backend.may_have_profile backend)
    && not e.Lane_addon_instance.caller_opened
    && (match standing e with
        | Serving _ | Coming_up | Recovering _ -> true
        | Ended _ | Leaving | Removed -> false) in
  match first declares with
  | Some backend -> backend
  | None -> Option.value (first can_open_it) ~default:Browser_lane.Backend.Ego

let open_ego_space ~replacing ~config ~access ~name ~profile =
  let refused detail = Error (Ego_space_not_started (Lane_addon_operation.Request_rejected detail)) in
  let checked profile_id = Browser_configuration.validate_admission (Profiled_space { name; profile_id })
    |> Result.map_error (fun detail -> Ego_space_not_started (Lane_addon_operation.Request_rejected ("an ego Space to open " ^ detail))) in
  let* () = match profile with
    | Some profile_id -> checked profile_id
    | None -> if String.trim name <> "" then Ok ()
        else refused "an ego Space to open must name a non-empty task space" in
  (* Starting a host process is the operator's to allow. A Keeper is allowed
     this one, with the package the operator admitted; a caller with no
     Keeper behind it is not. *)
  let* () = match access with
    | Lane_addon_sources.Keeper _ | Operator_configuration -> Ok ()
    | Unauthenticated -> refused "an ego Space is opened by a Keeper or by the operator" in
  let* sw = match Eio_context.get_root_switch_opt () with
    | Some sw -> Ok sw
    | None -> Error (Ego_space_not_started (Lane_addon_operation.Runtime_failed "server background owner unavailable")) in
  (* The installation this call attached. It is read and written on the
     owner domain only. *)
  let attached_here = ref None in
  (* A caller that leaves while its worker comes up leaves an installation
     nobody waits for, and a worker that never answers its start would stand
     as a controller nobody can observe. The wrapper also takes the answer of
     a wait that was woken before the cancellation arrived. Either way nobody
     answers for the installation, so what this call attached is detached
     whenever the call ends in an exception. Another caller that was answered
     the same installation meanwhile loses it and opens the name again, as
     when the caller that attached it leaves during the host's reading. *)
  let abandoned () =
    (* Taken and cleared before the detach is forked: the fork can yield, and
       the other side's undo then finds nothing to detach a second time. *)
    let taken = !attached_here in
    attached_here := None;
    Option.iter (fun (m, e) -> detach_for_leaving_caller ~sw m e) taken in
  (* A tool call: its caller's cancellation reaches the waits below. *)
  match Lane_addon_tool_call.with_tool_call_owner ~abandoned (fun () ->
  let m = Lane_addon_instance.manager config in
  (* The mutex every Attach and Detach holds. Two callers that ask for one
     name at once are served one after the other: the second finds the
     installation the first attached and waits for the same start. *)
  let step () = Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
    let entries = Lane_addon_instance.entries m in
    let backend = browser_for ~name ~profile entries in
    let known = List.filter_map (fun (e : Lane_addon_instance.entry) ->
      if serves backend e then Some (known_ego ~access ~replacing e) else None) entries in
    let attach (source : Lane_addon_instance.entry) ~profile_id =
      let* () = checked profile_id in
      let binding = `Assoc ["sources", `List [];
        "space", Browser_configuration.admission_to_json (Profiled_space { name; profile_id })] in
      let* () = Browser_ego_installation.validate source.Lane_addon_instance.package.worker_service binding
        |> Result.map_error (fun detail -> Ego_space_not_started (Lane_addon_operation.Request_rejected detail)) in
      (* The attach does not wait for the worker. A caller cancelled in
         the middle of it would leave an installation nobody watches, so
         the attach and its watcher are one step. *)
      let* e = Eio.Cancel.protect (fun () ->
        let* e = Lane_addon_attach.attach_live_entry ~sw m ~run_id:source.Lane_addon_instance.run_id ~package:source.Lane_addon_instance.package ~binding ~webhook_actions:[] ~webhook_outputs:[]
            ~configuration:None ~source_access:access ~visibility:source.Lane_addon_instance.visibility
            ~max_exact_in_flight:source.Lane_addon_instance.max_exact_in_flight ~caller_opened:true in
        attached_here := Some (m, e);
        retire_when_ended ~sw m e;
        Ok e)
        |> Result.map_error (fun detail ->
          Log.Misc.error "An ego Space a caller asked for was not attached with the package of instance %s: %s"
            source.Lane_addon_instance.instance_id detail;
          Ego_space_not_started (Lane_addon_operation.Runtime_failed
            "the installation for the ego Space could not be attached; the operator reads why in the server log")) in
      Ok (Placed (e, true)) in
    (* [old], which a caller opened, goes before a new installation is
       attached. Its detach begins under the lock; the cleanup is waited for
       outside it, so no Attach or Detach waits behind this call's. A detach
       that was not recorded has begun all the same, and the next call finds
       it leaving. *)
    let stop (old : Lane_addon_instance.entry) ~was_live = match Lane_addon_attach.detach_entry ~sw m old with
      | Ok (_ : Yojson.Safe.t) -> Ok (After { old; was_live })
      | Error detail ->
          operator_reads old ~doing:"recording its detach" detail;
          Error (Ego_space_start_failed (Printf.sprintf
            "the detach of ego installation %s, which a caller opened, was not recorded, so no Space was opened; the operator reads why in the server log"
            old.Lane_addon_instance.instance_id)) in
    (* An installation that ended is replaced when somebody asks for its Space
       again, as the configuration pass replaces a failed declaration. One
       that runs is waited for and never replaced, unless the host found it
       serving no connection: whoever asks for the name may be another caller
       than the one that uses it. *)
    match Opening.decide String.equal String.equal name profile known with
    | Opening.Wait_for e -> Ok (Placed (e, false))
    | Opening.Wait_until_gone old -> Ok (After { old; was_live = false })
    | Opening.Stop_first (old, was_live) -> stop old ~was_live
    | Opening.Start_with (source, profile_id) -> attach source ~profile_id
    | Opening.Refuse why ->
        let without_profile = browser_for ~name ~profile:None entries in
        let passed_over = if without_profile = backend then None else Some without_profile in
        refused (why_not_opened ~name ~passed_over why)) in
  (* The name is looked for again once an installation that went first is
     gone. [stopped] says an earlier round stopped a live one. *)
  let rec place ~stopped = match step () with
    | Ok (Placed (e, attached)) -> Ok (e, attached)
    | Ok (After { old; was_live }) ->
        let stopped = stopped || was_live in
        (match Lane_addon_instance_record.await_settled old with
         | Ok () -> place ~stopped
         | Error detail ->
             let detail = Printf.sprintf
               "%s, so no Space was opened. No ego command is served while it stays; asking again tries its removal again"
               (not_removed old ~doing:"its cleanup" detail) in
             if stopped then Error (Ego_space_start_failed detail)
             else Error (Ego_space_not_started (Lane_addon_operation.Runtime_failed detail)))
    | Error (Ego_space_not_started error as unchanged) ->
        if stopped then Error (Ego_space_start_failed (Printf.sprintf
          "the installation that served ego Space %S was stopped, and a new one was not started: %s"
          name (Lane_addon_operation.error_to_string error)))
        else Error unchanged
    | Error (Ego_space_start_failed _ as failure) -> Error failure in
  match place ~stopped:false with
  | Error error -> Error error
  | Ok ((e : Lane_addon_instance.entry), attached) ->
  let rec answer () = match standing e with
    | Coming_up | Recovering _ -> Eio.Condition.await_no_mutex e.Lane_addon_instance.changed; answer ()
    | Serving connection ->
        (match Lane_addon_browser_service.browser_service_of e connection with
         | Some ego_service -> Ok { ego_service; attached; ego_profile = declared_profile e }
         | None -> Error (Ego_space_start_failed "the installation opened for the ego Space is not a browser service"))
    | Ended _ | Leaving | Removed ->
        (* The watcher, or another caller's reading, may have begun the
           detach already. The failure is read before that detach is done. *)
        let cause = if has_failed e then "its installation failed"
          else "its installation was detached before it served" in
        if not attached then
          Error (Ego_space_start_failed (Printf.sprintf "ego Space %S did not open: %s" name cause))
        else
        (* What this call attached and cannot answer for is gone before the
           call returns. *)
        let removal = match retire ~sw m e ~ended_only:false with
          | Ok () -> "The installation started for it was removed"
          | Error unremoved -> unremoved in
        let in_profile = match declared_profile e with
          | Some profile_id -> Printf.sprintf " in Profile %S" profile_id
          | None -> "" in
        Error (Ego_space_start_failed (Printf.sprintf
          "ego Space %S did not open%s: %s. %s. A worker that started says why in the server log under instance %s. ego does not open a Space whose name a Space the operator made holds, one that already lives in another Profile, or one in a Profile id it does not list. list_spaces on an ego connection lists the Profile ids and the Spaces ego has"
          name in_profile cause removal e.Lane_addon_instance.instance_id)) in
  answer ()) with
  | answer -> answer
  (* On the owner domain the work has undone it already and this finds
     nothing. A caller on another domain may have lost an answer the work
     returned, or be ahead of work that has not stopped yet: the first is
     undone here, the second where the work stops. *)
  | exception exn -> Lane_addon_tool_call.raise_after ~undo:(fun () -> Eio_context.run_on_owner_domain abandoned) exn

(* Returns once no installation of [backends] is coming up, observing again
   after a failure, or being detached. An
   installation a caller opened that ended is detached by its watcher; that
   is done here as well, so a reading does not find it between its end and
   its detach. One whose detach failed is not tried twice. *)
type unsettled = Awaited of Lane_addon_instance.entry | Retired_here of Lane_addon_instance.entry
let await_ego_installations_settled ~config ~backends =
  match Eio_context.get_root_switch_opt () with
  | None -> ()
  | Some sw -> Lane_addon_tool_call.with_tool_call_owner (fun () ->
      match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
      | None -> ()
      | Some m ->
          let rec settle ~unretired =
            let unsettled (e : Lane_addon_instance.entry) = if not (List.exists (fun backend -> serves backend e) backends) then None else match standing e with
              | Coming_up | Recovering _ | Leaving -> Some (Awaited e)
              | Ended _ when e.Lane_addon_instance.caller_opened && not (List.mem e.Lane_addon_instance.instance_id unretired) -> Some (Retired_here e)
              | Serving _ | Ended _ | Removed -> None in
            match List.find_map unsettled (Lane_addon_instance.entries m) with
            | None -> ()
            | Some (Awaited e) -> Eio.Condition.await_no_mutex e.Lane_addon_instance.changed; settle ~unretired
            | Some (Retired_here e) ->
                (match retire ~sw m e ~ended_only:true with
                 | Ok () -> settle ~unretired
                 | Error (_ : string) -> settle ~unretired:(e.Lane_addon_instance.instance_id :: unretired)) in
          settle ~unretired:[])

(* Whether another ego installation is told to serve this Space by its
   number. The runtime does not know such a Space's name, and its worker
   lists the Space only to callers that read that installation, so a caller
   that opened the Space by name may not see its second controller. *)
let ego_space_declared_by_number ~config ~backend ~except id = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
  | None -> false
  | Some m -> List.exists (fun (e : Lane_addon_instance.entry) ->
      serves backend e && not (String.equal e.Lane_addon_instance.instance_id except)
      && (match standing e with
          | Serving _ | Coming_up | Recovering _ | Ended _ | Leaving -> true
          | Removed -> false)
      && (match ego_space_of e with
          | Some (Browser_configuration.Agent_space declared | Claim_operator_space declared) -> declared = id
          | Some (Browser_configuration.Profiled_space _) | None -> false)) (Lane_addon_instance.entries m))

let abandon_ego_space ~config (opened : opened_ego_space) =
  match Eio_context.get_root_switch_opt () with
  | None -> Error (Lane_addon_operation.Runtime_failed "server background owner unavailable")
  | Some sw ->
      (match Lane_addon_tool_call.with_tool_call_owner (fun () ->
        match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
        | None -> Ok false
        | Some m ->
            (match Hashtbl.find_opt m.Lane_addon_instance.entries opened.ego_service.Lane_addon_browser_service.instance_id with
             | None -> Ok false
             | Some e when not e.Lane_addon_instance.caller_opened -> Ok false
             | Some e ->
                 let* () = Lane_addon_operation.runtime_result (retire ~sw m e ~ended_only:false) in
                 Ok true)) with
       | answer -> answer
       (* The host found this installation to be a second controller of its
          Space, or could not answer for it. A caller cancelled before the
          detach began, or while it ran, would leave it, so the server then
          detaches it. The installation is known before the work starts, so
          this does not wait for the work to stop. *)
       | exception exn ->
           Lane_addon_tool_call.raise_after ~undo:(fun () -> discard_caller_opened ~sw ~config opened.ego_service.Lane_addon_browser_service.instance_id) exn)

let discard_ego_space ~config (opened : opened_ego_space) =
  match Eio_context.get_root_switch_opt () with
  | None -> ()
  | Some sw ->
      (* The caller raises its own exception after this, so one raised here,
         as when the server's switch is already off, is logged. *)
      (try discard_caller_opened ~sw ~config opened.ego_service.Lane_addon_browser_service.instance_id with exn ->
        Log.Misc.error "Lane Add-on instance %s, an ego Space a caller left: its detach was not begun: %s"
          opened.ego_service.Lane_addon_browser_service.instance_id (Printexc.to_string exn))
