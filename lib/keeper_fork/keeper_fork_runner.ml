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


type t =
  { store : Store.t
  ; hooks : hooks
  ; requested : bool Atomic.t
  ; generation : int Atomic.t
  ; work : Eio.Semaphore.t
  }

let store t = t.store

let signal t =
  if Atomic.compare_and_set t.requested false true then Eio.Semaphore.release t.work
;;

(* Only an external readiness hint starts a new attempt for an unavailable
   station. Completing a sibling must never make a tight retry loop. *)
let pulse t = Atomic.incr t.generation; signal t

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

type live =
  { writers : (string, Store.row * unit Eio.Promise.u) Hashtbl.t
  ; delivering : (string * string, unit) Hashtbl.t
  ; observing : (string * string, unit) Hashtbl.t
  ; capturing : (station, unit) Hashtbl.t
  ; querying : (station, unit) Hashtbl.t
  ; prepared : (string, int * Store.row * (Store.row -> plan)) Hashtbl.t
  ; deferred : (string, int) Hashtbl.t
  }

let deferred t live (r : Store.row) =
  Hashtbl.find_opt live.deferred r.id = Some (Atomic.get t.generation)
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
  if not (current t r) then finish t r (Writer_exited "owner paused or changed before model dispatch")
  else match Eio.Fiber.first prepare interrupted with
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
  | Some evidence -> finish t r (Destination_closed evidence)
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

let fill t ~sw live ~keeper ~trace ~slots ~blocked candidates =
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
    List.iter (fun (r : Store.row) -> Hashtbl.remove live.prepared r.id) prepared;
    List.iter (fun (r : Store.row) ->
      let run = Hashtbl.find jobs r.id in
      let stopped, stop = Eio.Promise.create () in
      launch t ~sw ~keeper live.writers r.id (r,stop) (fun () -> compute t run r stopped))
      claimed
;;

let read_question t ~sw live ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let station = keeper,r.input.trace,installation in
  if not (deferred t live r) && reserve station then
    launch t ~sw ~keeper live.capturing station () (fun () ->
      let generation = Atomic.get t.generation in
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
let preflight t ~sw live ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let station = keeper,r.input.trace,installation in
  if not (deferred t live r) && reserve station then
    launch t ~sw ~keeper live.querying station () (fun () ->
      let generation = Atomic.get t.generation in
      if not (current t r) then false
      else match t.hooks.panel r with
        | Wait_for_station ->
          (* This conversation is known. Revisit the installation for
             another conversation while the deferred one stays asleep. *)
          defer live generation r;
          true
        | Prepared run ->
          if generation = Atomic.get t.generation then
            Hashtbl.replace live.prepared r.id (generation,r,run);
          true)
;;

let inspect_hold t ~sw live ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let key = keeper,installation in
  if not (deferred t live r) && reserve key then
    launch t ~sw ~keeper live.observing key () (fun () ->
      let generation = Atomic.get t.generation in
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

let discover_keeper t ~sw live ~present keeper =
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
      let slots = t.hooks.slots ~keeper in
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
      let candidates = ref [] and prepared = ref 0 in
      let consider (r : Store.row) =
        let key = Keeper_fork.resource r.input in
        if !busy < slots && not (Hashtbl.mem seen key)
           && not (List.exists (Keeper_fork.same_resource key) !blocked) then (
          Hashtbl.add seen key ();
          match r.input.source with
          | Thought _ -> candidates := (r,t.hooks.prepare) :: !candidates
          | Panel p ->
            (match Hashtbl.find_opt live.prepared r.id with
             | Some (generation,prior,run)
               when generation = Atomic.get t.generation && Int64.equal prior.revision r.revision ->
               incr prepared;
               candidates := (prior,run) :: !candidates
             | None | Some _ ->
               Hashtbl.remove live.prepared r.id;
               if !prepared < slots then preflight t ~sw live ~reserve:(query ~slots)
                   ~installation:p.installation r)
          | Panel_delivery _ -> ())
      in
      if slots <= 0 then
        List.iter (fun (r : Store.row) -> Hashtbl.remove live.prepared r.id) mine;
      if slots > 0 then List.iter (fun (r : Store.row) ->
        match r.input.source,r.phase with
        | Panel_delivery p, Awaiting_snapshot when not (Hashtbl.mem stations p.installation) ->
          Hashtbl.add stations p.installation ();
          read_question t ~sw live ~reserve:(capture ~slots) ~installation:p.installation r
        | (Thought _ | Panel _ | Panel_delivery _), Waiting -> consider r
        | (Thought _ | Panel _ | Panel_delivery _),
          (Awaiting_snapshot | Running | Stopping | Dispatching _ | Ready _ | Joined _) -> ()) mine;
      if !candidates <> [] then
        fill t ~sw live ~keeper ~trace ~slots ~blocked:!blocked (List.rev !candidates)
;;

let discover t ~sw live =
  match t.hooks.io.run (fun () -> Store.owners t.store) with
  | Error error -> report t (Store.describe error)
  | Ok owners ->
    let present = Hashtbl.create 32 in
    List.iter (fun keeper ->
      protect t ~keeper (fun () -> discover_keeper t ~sw live ~present keeper)) owners;
    let prune table =
      Hashtbl.filter_map_inplace (fun id value ->
        if Hashtbl.mem present id then Some value else None) table in
    prune live.prepared;
    prune live.deferred
;;

let start ~sw store hooks =
  let t = { store; hooks; requested = Atomic.make false; generation = Atomic.make 0;
            work = Eio.Semaphore.make 0 } in
  Eio.Switch.check sw;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run ~name:"keeper-forks" (fun sw ->
      let live = { writers = Hashtbl.create 16; delivering = Hashtbl.create 16;
                   observing = Hashtbl.create 16; capturing = Hashtbl.create 16;
                   querying = Hashtbl.create 16; prepared = Hashtbl.create 16;
                   deferred = Hashtbl.create 16 } in
      let rec loop () =
        Eio.Semaphore.acquire t.work;
        Atomic.set t.requested false;
        protect t (fun () -> discover t ~sw live);
        loop ()
      in loop ()));
  pulse t;
  t
;;
