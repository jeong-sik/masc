module Store = Keeper_fork_store

type effect_result =
  | Confirmed of string
  | Not_applied of string
  | Unconfirmed of string

type capture =
  | Question of Keeper_fork.invitation * string
  | Not_available
  | Refusal of string

type plan =
  | Proposal of Keeper_fork.draft
  | Authorized_effect of Keeper_fork.draft * (Store.row -> effect_result)
  | Failed of string

type preflight = Wait_for_station | Prepared of (Store.row -> plan)

type io = { run : 'a. (unit -> 'a) -> 'a }

type hooks =
  { now : unit -> float
  ; io : io
  ; slots : keeper:string -> int
  ; active_trace : keeper:string -> string option
  ; capture : Store.row -> capture
  ; panel : Store.row -> preflight
  ; prepare : Store.row -> plan
  ; deliver : Store.row -> receipt:string -> (string, string) result
  ; observe : Store.row -> string option
  ; error : keeper:string option -> string -> unit
  }


module Stations = Map.Make (String)

type t =
  { store : Store.t
  ; hooks : hooks
  ; requested : bool Atomic.t
  ; sleep : float -> unit
  ; maintenance : int Atomic.t
  ; stations : int Stations.t Atomic.t
  ; work : Eio.Semaphore.t
  }

let store t = t.store

let signal t =
  if Atomic.compare_and_set t.requested false true then Eio.Semaphore.release t.work
;;

(* Only an external readiness hint starts a new attempt for an unavailable
   station. Completing a sibling must never make a tight retry loop. *)
let pulse t = Atomic.incr t.maintenance; signal t

let version changes installation =
  Option.value ~default:0 (Stations.find_opt installation changes)
;;

let station_changed t ~installation =
  let rec update () =
    let before = Atomic.get t.stations in
    let after = Stations.add installation (1 + version before installation) before in
    if not (Atomic.compare_and_set t.stations before after) then update ()
  in
  update ();
  signal t
;;

let inventory t installation = version (Atomic.get t.stations) installation
let generation t installation = Atomic.get t.maintenance,inventory t installation

let unchanged_inventory t (input : Keeper_fork.input) =
  match input.source with
  | Thought _ -> (fun () -> true)
  | Panel_delivery _ -> (fun () -> false)
  | Panel p ->
    let initial = inventory t p.installation in
    (fun () -> inventory t p.installation = initial)
;;

let submit t input =
  let now = t.hooks.now () in
  let result = t.hooks.io.run (fun () -> Store.submit t.store ~now input) in
  signal t;
  result
;;

let change t row c =
  let now = t.hooks.now () in
  t.hooks.io.run (fun () -> Store.change t.store ~now row c)
;;

let cancel t row =
  let now = t.hooks.now () in
  let result = t.hooks.io.run (fun () -> Store.request_cancel t.store ~now row) in
  signal t;
  result
;;

(* Only the supervisor's domain accesses these reservations. No request
   fiber is an ancestor of an execution, including its ambient bindings. *)
type station = string * string * string

type window =
  { mutable batch : int
  ; mutable rechecking : (string * unit ref) option
  }

type live =
  { writers : (string, Store.row * unit Eio.Promise.u) Hashtbl.t
  ; delivering : (string * string, unit) Hashtbl.t
  ; observing : (string * string, unit) Hashtbl.t
  ; capturing : (station, unit) Hashtbl.t
  ; querying : (station, unit) Hashtbl.t
  ; prepared : (string, int * Store.row * (Store.row -> plan)) Hashtbl.t
  ; deferred : (string, int * int) Hashtbl.t
  ; windows : (string * string, window) Hashtbl.t
  ; displaced : (string, int64 * float) Hashtbl.t
  }

let deferred t live installation (r : Store.row) =
  Hashtbl.find_opt live.deferred r.id = Some (generation t installation)
;;

let defer live generation (r : Store.row) =
  Hashtbl.replace live.deferred r.id generation
;;

(* Only this supervisor launches children. Mark a key before launch and
   keep it in the scan even if the child exits while the scan is in I/O.
   A stale row can then neither repeat an acknowledgement nor re-read
   an invitation that was already sealed. *)
let reservation table =
  let seen = Hashtbl.copy table in
  fun key ->
    let available = Keeper_fork_laws.may_launch
        (Hashtbl.mem seen key) (Hashtbl.mem table key) in
    if available then Hashtbl.add seen key ();
    available
;;

(* Each read stage gets capacity for one candidate per slot plus one
   lookahead. A single slow installation cannot monopolize the reads
   of a one-slot Keeper. A station still has at most one read per stage. *)
let read_reservation ~keeper ~owner table =
  let reserve = reservation table in
  let active = ref (Hashtbl.fold (fun key _ count ->
      if String.equal keeper (owner key) then count + 1 else count) table 0) in
  fun ~slots key ->
    if !active > slots || not (reserve key) then false
    else (incr active; true)
;;

let report t ?keeper detail =
  match t.hooks.error ~keeper detail with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
  | exception _ -> ()
;;

let protect t ?keeper f =
  match f () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
  | exception exn -> report t ?keeper (Printexc.to_string exn)
;;

let write_error t (r : Store.row) = function
  | Store.Stale_revision ->
    (* A concurrent stop or confirmation won. Reload after this writer leaves. *)
    true
  | (Invalid _ | Unavailable _ | Corrupt _ | Input_conflict
    | Invalid_transition | Receipt_mismatch) as error ->
    report t ~keeper:r.input.keeper (Store.describe error);
    false
;;

let finish t (r : Store.row) update =
  match change t r update with
  | Ok _ -> true
  | Error error -> write_error t r error
;;

let current t (r : Store.row) =
  Option.equal String.equal (t.hooks.active_trace ~keeper:r.input.keeper) (Some r.input.trace)
;;

let compute t run (r : Store.row) stopped =
  let prepare () =
    match run r with
    | plan -> Some plan
    | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
    | exception exn -> Some (Failed (Printexc.to_string exn))
  in
  let interrupted () = Eio.Promise.await stopped; None in
  match t.hooks.io.run (fun () -> Store.can_compute t.store r) with
  | Error error -> write_error t r error
  | Ok false -> true
  | Ok true when not (current t r) ->
    finish t r (Writer_exited "owner paused or changed before model dispatch")
  | Ok true ->
  match Eio.Fiber.first prepare interrupted with
  | None -> true
  | Some (Failed reason) -> finish t r (Refused reason)
  | Some (Proposal draft) -> finish t r (Propose draft)
  | Some (Authorized_effect _) when not (current t r) ->
    finish t r (Writer_exited "owner paused or changed before effect intent")
  | Some (Authorized_effect (draft, issue)) ->
    (match change t r (Begin_effect (draft, Authorized)) with
     | Error error -> write_error t r error
     | Ok sending ->
       let update =
         if not (current t r) then Store.Refused "Keeper lifetime no longer active"
         else match issue sending with
         | Confirmed receipt -> Store.Applied receipt
         | Not_applied reason -> Refused reason
         | Unconfirmed reason -> Outcome_unknown reason
         | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
         | exception exn -> Outcome_unknown (Printexc.to_string exn)
       in
       finish t sending update)
;;

let deliver t (r : Store.row) =
  if not (current t r) then false
  else match Store.receipt r with
  | None -> report t ~keeper:r.input.keeper "ready fork has no receipt"; false
  | Some receipt ->
    let result =
      match t.hooks.deliver r ~receipt with
      | result -> result
      | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
      | exception exn -> Error (Printexc.to_string exn)
    in
    (match result with
     | Ok proof when String.equal receipt proof ->
       let now = t.hooks.now () in
       (match t.hooks.io.run (fun () -> Store.accept_receipt t.store ~now r proof) with
        | Ok _ -> true
        | Error error -> write_error t r error)
     | Ok _ | Error _ ->
       let detail = match result with
         | Ok _ -> Store.describe Receipt_mismatch
         | Error s -> s in
       report t ~keeper:r.input.keeper detail;
       (match r.last_delivery_failure with
        | Some (_, previous) when String.equal previous detail -> ()
        | None | Some _ -> ignore (finish t r (Delivery_failed detail) : bool));
       false)
;;

let observe t (r : Store.row) =
  if Option.is_none (t.hooks.active_trace ~keeper:r.input.keeper) then false
  else match t.hooks.observe r with
  | None -> false
  | Some evidence ->
    let now = t.hooks.now () in
    match t.hooks.io.run (fun () -> Store.confirm_closed t.store ~now r evidence) with
    | Ok _ -> true
    | Error error -> write_error t r error
;;

let launch t ~sw ~keeper table key value f =
  Eio.Switch.check sw;
  Hashtbl.add table key value;
  Eio.Fiber.fork ~sw (fun () ->
    protect t ~keeper (fun () ->
      let again = Fun.protect ~finally:(fun () -> Hashtbl.remove table key) (fun () ->
        Eio.Fiber.yield ();
        f ()) in
      if again then signal t))
;;

(* A ready question lost the remaining capacity during its read. Keep
   just the revision and a bounded opportunity to revalidate. Repeated
   displacement gets a longer opportunity, up to one second. *)
let displaced live (r : Store.row) =
  let delay = match Hashtbl.find_opt live.displaced r.id with
    | Some (revision,prior) when Int64.equal revision r.revision -> min 1. (2. *. prior)
    | Some _ | None -> 0.1 in
  Hashtbl.replace live.displaced r.id (r.revision,delay)
;;

let lose_capacity live window (rows : Store.row list) =
  window.batch <- window.batch + 1;
  List.iter (fun (r:Store.row) ->
    if Hashtbl.mem live.prepared r.id then (
      displaced live r;
      Hashtbl.remove live.prepared r.id)) rows
;;

let fill t ~sw live ~window ~mine ~room ~keeper ~trace ~slots ~blocked candidates =
  let prepared = List.map fst candidates in
  let jobs = Hashtbl.create (List.length candidates) in
  List.iter (fun ((r : Store.row),run) -> Hashtbl.add jobs r.id run) candidates;
  let now = t.hooks.now () in
  match t.hooks.io.run (fun () ->
      Store.claim_pass t.store ~keeper ~trace ~slots ~now ~blocked ~prepared) with
  | Error error -> report t ~keeper (Store.describe error)
  | Ok claimed ->
    (* A preflight is single use. A ready question displaced by an
       earlier ticket must be re-read when there is room. *)
    if List.length claimed >= room then lose_capacity live window mine;
    List.iter (fun (r : Store.row) -> Hashtbl.remove live.prepared r.id) prepared;
    List.iter (fun (r : Store.row) ->
      Hashtbl.remove live.displaced r.id;
      let run = Hashtbl.find jobs r.id in
      let stopped, stop = Eio.Promise.create () in
      launch t ~sw ~keeper live.writers r.id (r,stop) (fun () -> compute t run r stopped))
      claimed
;;

let read_question t ~sw live ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let station = keeper,r.input.trace,installation in
  if not (deferred t live installation r) && reserve station then
    launch t ~sw ~keeper live.capturing station () (fun () ->
      let generation = generation t installation in
      if not (current t r) then false
      else match t.hooks.capture r with
        | Not_available -> defer live generation r; true
        | Refusal reason -> finish t r (Refused reason)
        | Question (invitation,context) ->
          if current t r then finish t r (Capture (invitation,context))
          else false)
;;

(* Validate the question outside every slot. No read is launched for a
   second ticket in the same conversation. A slot grant includes the
   validated row revision in the transaction which makes it Running. *)
let preflight t ~sw live ~window ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let station = keeper,r.input.trace,installation in
  if not (deferred t live installation r) && reserve station then (
    (* Take both versions before yielding. Another admission can take
       the last slot before this child even begins its read. *)
    let batch = window.batch and generation = generation t installation in
    let token = ref () in
    let release () =
      match window.rechecking with
      | Some (_,current) when current == token -> window.rechecking <- None; signal t
      | None | Some _ -> () in
    (match window.rechecking,Hashtbl.find_opt live.displaced r.id with
     | None,Some (revision,delay) when Int64.equal revision r.revision ->
       (* Later work can still use every other slot. The alarm releases
          a preference alone. It has no power to cancel the read. *)
       window.rechecking <- Some (r.id,token);
       Eio.Fiber.fork ~sw (fun () -> t.sleep delay; release ())
     | (None | Some _), (None | Some _) -> ());
    launch t ~sw ~keeper live.querying station () (fun () ->
      Fun.protect ~finally:release (fun () ->
        if not (current t r) then false
        else match t.hooks.panel r with
          | (Wait_for_station | Prepared _)
            when not (Option.exists ((==) window)
              (Hashtbl.find_opt live.windows (keeper,r.input.trace))) ->
            (* A pause can retire this window even if the same trace
               later resumes. The new window owns its own capacity. *)
            true
          | Wait_for_station ->
            defer live generation r;
            true
          | Prepared run ->
            if snd generation = inventory t installation then (
              if batch <> window.batch then displaced live r
              else Hashtbl.replace live.prepared r.id (snd generation,r,run));
            true)))
;;

let inspect_hold t ~sw live ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let key = keeper,installation in
  if not (deferred t live installation r) && reserve key then
    launch t ~sw ~keeper live.observing key () (fun () ->
      let generation = generation t installation in
      if observe t r then true
      else (
        (* Check each old destination once per readiness generation. The
           next scan can inspect another key on that station. *)
        defer live generation r;
        true))
;;

(* Only the supervisor owns launches. A writer missing from both the
   live and the pre-read set exited in a previous process. *)
let reconcile t live ~absent (r : Store.row) =
  match r.phase with
  | Running | Stopping | Dispatching _ ->
    (match Hashtbl.find_opt live.writers r.id with
     | Some (_,stop) ->
       if r.phase = Stopping then ignore (Eio.Promise.try_resolve stop () : bool)
     | None ->
       if absent r.id && finish t r (Writer_exited "writer exited before settlement") then signal t)
  | Ready _ | Joined _ | Awaiting_snapshot | Waiting -> ()
;;

let discover_keeper t ~sw live ~present ~traces keeper =
  let station (k,_,_) = k in
  let can_deliver = reservation live.delivering in
  let capture = read_reservation ~keeper ~owner:station live.capturing in
  let query = read_reservation ~keeper ~owner:station live.querying in
  let observe = read_reservation ~keeper ~owner:fst live.observing in
  let starting = Hashtbl.copy live.writers in
  let absent id = Keeper_fork_laws.may_launch
      (Hashtbl.mem starting id) (Hashtbl.mem live.writers id) in
  match t.hooks.io.run (fun () -> Store.pending_for t.store ~keeper) with
  | Error error -> report t ~keeper (Store.describe error)
  | Ok rows ->
    List.iter (fun (r : Store.row) ->
      Hashtbl.replace present r.id ();
      protect t ~keeper (fun () -> reconcile t live ~absent r)) rows;
    let current = t.hooks.active_trace ~keeper in
    let visible (row : Store.row) = Option.equal String.equal current (Some row.input.trace) in
    let mine = List.filter visible rows in
    (* Prepared closures hold a private snapshot and the original live
       export. Never retain them on a pause or across a lifetime change. *)
    List.iter (fun (r : Store.row) ->
      if not (visible r && r.phase = Waiting) then Hashtbl.remove live.prepared r.id) rows;
    (* Keep at most one canonical delivery active in this lifetime,
       including between discovery and a returning acknowledgement. *)
    (match Store.ready_in_order mine with
     | [] -> ()
     | r :: _ ->
       let owner = keeper, r.input.trace in
       if can_deliver owner then
         launch t ~sw ~keeper live.delivering owner () (fun () -> deliver t r));
    match current with
    | None -> ()
    | Some trace ->
      Hashtbl.replace traces (keeper,trace) ();
      let slots = t.hooks.slots ~keeper in
      let window = match Hashtbl.find_opt live.windows (keeper,trace) with
        | Some w -> w
        | None ->
          let w = {batch=0;rechecking=None} in
          Hashtbl.replace live.windows (keeper,trace) w; w in
      let seen = Hashtbl.create 16 and stations = Hashtbl.create 4 in
      let busy = ref 0 and blocked = ref [] in
      List.iter (fun (r : Store.row) ->
        if Keeper_fork_laws.occupied r.phase then incr busy;
        if Store.held r || Keeper_fork_laws.occupied r.phase || not (absent r.id) then
          blocked := Keeper_fork.resource r.input :: !blocked;
        match r.input.source with
        | Panel p when Store.held r ->
          inspect_hold t ~sw live ~reserve:(observe ~slots) ~installation:p.installation r
        | Panel _ | Panel_delivery _ | Thought _ -> ()) rows;
      let room = slots - !busy in
      let candidates = ref [] and offered = ref 0 in
      let offer job = incr offered; candidates := job :: !candidates in
      let consider (r : Store.row) =
        let key = Keeper_fork.resource r.input in
        if !offered < room && not (Hashtbl.mem seen key)
           && not (List.exists (Keeper_fork.same_resource key) !blocked) then (
          Hashtbl.add seen key ();
          match r.input.source with
          | Thought _ -> offer (r,t.hooks.prepare)
          | Panel p ->
            (match Hashtbl.find_opt live.prepared r.id with
             | Some (generation,prior,run)
               when generation = inventory t p.installation && Int64.equal prior.revision r.revision ->
               offer (prior,run)
             | None | Some _ ->
               Hashtbl.remove live.prepared r.id;
               preflight t ~sw live ~window ~reserve:(query ~slots)
                   ~installation:p.installation r)
          | Panel_delivery _ -> ())
      in
      if room <= 0 then lose_capacity live window mine;
      if slots > 0 then List.iter (fun (r : Store.row) ->
        match r.input.source,r.phase with
        | Panel_delivery p, Awaiting_snapshot when not (Hashtbl.mem stations p.installation) ->
          Hashtbl.add stations p.installation ();
          read_question t ~sw live ~reserve:(capture ~slots) ~installation:p.installation r
        | (Thought _ | Panel _ | Panel_delivery _), Waiting -> consider r
        | (Thought _ | Panel _ | Panel_delivery _),
          (Awaiting_snapshot | Running | Stopping | Dispatching _ | Ready _ | Joined _) -> ()) mine;
      let limit = match window.rechecking with
        | Some (id,_) when List.exists (fun (r:Store.row) -> r.id = id && r.phase = Waiting) mine ->
          slots - 1
        | Some _ | None -> slots in
      if !candidates <> [] && limit > !busy then
        fill t ~sw live ~window ~mine ~room ~keeper ~trace ~slots:limit ~blocked:!blocked
          (List.rev !candidates)
;;

let discover t ~sw live =
  match t.hooks.io.run (fun () -> Store.owners t.store) with
  | Error error -> report t (Store.describe error)
  | Ok owners ->
    let present = Hashtbl.create 32 and traces = Hashtbl.create 16 in
    List.iter (fun keeper ->
      protect t ~keeper (fun () -> discover_keeper t ~sw live ~present ~traces keeper)) owners;
    let prune keys table =
      Hashtbl.filter_map_inplace (fun id value ->
        if Hashtbl.mem keys id then Some value else None) table in
    prune present live.prepared;
    prune present live.deferred;
    prune present live.displaced;
    prune traces live.windows
;;

let start ?(sleep=Eio_unix.sleep) ~sw store hooks =
  let t = { store; hooks; sleep; requested = Atomic.make false; maintenance = Atomic.make 0;
            stations = Atomic.make Stations.empty;
            work = Eio.Semaphore.make 0 } in
  Eio.Switch.check sw;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run ~name:"keeper-forks" (fun sw ->
      let live = { writers = Hashtbl.create 16; delivering = Hashtbl.create 16;
                   observing = Hashtbl.create 16; capturing = Hashtbl.create 16;
                   querying = Hashtbl.create 16; prepared = Hashtbl.create 16;
                   deferred = Hashtbl.create 16; windows = Hashtbl.create 16;
                   displaced = Hashtbl.create 16 } in
      let rec loop () =
        Eio.Semaphore.acquire t.work;
        Atomic.set t.requested false;
        protect t (fun () -> discover t ~sw live);
        loop ()
      in loop ()));
  pulse t;
  t
;;
