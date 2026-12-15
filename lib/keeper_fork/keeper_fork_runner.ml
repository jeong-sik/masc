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
  | Wait_for_station
  | Proposal of Keeper_fork.draft
  | Authorized_effect of Keeper_fork.draft * (Store.row -> effect_result)
  | Failed of string

type io = { run : 'a. (unit -> 'a) -> 'a }

type hooks =
  { now : unit -> float
  ; io : io
  ; slots : keeper:string -> int
  ; active_trace : keeper:string -> string option
  ; capture : Store.row -> capture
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
type live =
  { writers : (string, Store.row * unit Eio.Promise.u) Hashtbl.t
  ; delivering : (string * string, unit) Hashtbl.t
  ; observing : (string, unit) Hashtbl.t
  ; capturing : (string * string * string, unit) Hashtbl.t
  ; deferred : (string * string, int * Keeper_fork.resource list) Hashtbl.t
  }

let blocked t live owner =
  match Hashtbl.find_opt live.deferred owner with
  | Some (generation,keys) when generation = Atomic.get t.generation -> keys
  | Some _ -> Hashtbl.remove live.deferred owner; []
  | None -> []
;;

let defer t live generation (r : Store.row) =
  let owner = r.input.keeper,r.input.trace in
  let keys = blocked t live owner in
  if generation = Atomic.get t.generation then (
    Hashtbl.replace live.deferred owner (generation, Keeper_fork.resource r.input :: keys);
    false)
  else true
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

let compute t live (r : Store.row) stopped =
  let generation = Atomic.get t.generation in
  let prepare () =
    match t.hooks.prepare r with
    | plan -> Some plan
    | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
    | exception exn -> Some (Failed (Printexc.to_string exn))
  in
  let interrupted () = Eio.Promise.await stopped; None in
  if not (current t r) then finish t r (Writer_exited "owner paused or changed before model dispatch")
  else match Eio.Fiber.first prepare interrupted with
  | None -> true
  | Some Wait_for_station ->
    (* A pre-model read saw a station that is still starting. The read
       has ended, so the slot can be returned without risking an effect. *)
    ignore (defer t live generation r : bool);
    finish t r (Writer_exited "station is not ready to read the invitation")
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
     | Ok proof when String.equal receipt proof -> finish t r (Acknowledge proof)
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
  Eio.Fiber.fork ~sw (fun () ->
    Hashtbl.add table key value;
    protect t ~keeper (fun () ->
      let again = Fun.protect ~finally:(fun () -> Hashtbl.remove table key) (fun () ->
        Eio.Fiber.yield ();
        f ()) in
      if again then signal t))
;;

let rec fill t ~sw live keeper =
  Eio.Switch.check sw;
  match t.hooks.active_trace ~keeper with
  | None -> ()
  | Some trace ->
    let slots = t.hooks.slots ~keeper in
    if slots > 0 then (
    let now = t.hooks.now () in
    (* A previous writer may surrender its SQLite reservation while this
       claim waits for the store. Exclude its resource through cleanup. *)
    let blocked = Hashtbl.fold (fun _ ((row : Store.row),_) keys ->
      if String.equal row.input.keeper keeper && String.equal row.input.trace trace
      then Keeper_fork.resource row.input :: keys else keys)
        live.writers (blocked t live (keeper,trace)) in
    match t.hooks.io.run (fun () -> Store.claim ~blocked t.store ~keeper ~trace ~slots ~now) with
    | Error error -> report t ~keeper (Store.describe error)
    | Ok None -> ()
    | Ok (Some r) ->
      let stopped, stop = Eio.Promise.create () in
      launch t ~sw ~keeper live.writers r.id (r,stop) (fun () -> compute t live r stopped);
      fill t ~sw live keeper)
;;

(* A scan runs to completion before another can claim. A writer absent
   here has exited the previous process, or finished all child cleanup in
   this supervisor. A stale scan racing settlement cannot override it. *)
let reconcile t ~sw live (r : Store.row) =
  let keeper = r.input.keeper in
  match r.phase with
  | Running | Stopping | Dispatching _ ->
    (match Hashtbl.find_opt live.writers r.id with
     | Some (_,stop) ->
       (match r.phase with
        | Stopping -> ignore (Eio.Promise.try_resolve stop () : bool)
        | Running | Dispatching _ | Awaiting_snapshot | Waiting | Ready _ | Joined _ -> ())
     | None ->
       if finish t r (Writer_exited "writer exited before settlement") then signal t)
  | Ready _ | Joined _ ->
    if Store.held r && not (Hashtbl.mem live.observing r.id)
       && Option.is_some (t.hooks.active_trace ~keeper)
    then launch t ~sw ~keeper live.observing r.id () (fun () -> observe t r)
  | Awaiting_snapshot | Waiting -> ()
;;

let capture t ~sw live ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let owner = keeper,r.input.trace in
  let station = keeper,r.input.trace,installation in
  let available () = not (List.exists (Keeper_fork.same_resource (Keeper_fork.resource r.input))
                              (blocked t live owner)) in
  if not (Hashtbl.mem live.capturing station) && available () && t.hooks.slots ~keeper > 0 then
    launch t ~sw ~keeper live.capturing station () (fun () ->
      let generation = Atomic.get t.generation in
      if not (current t r) then false
      else match t.hooks.capture r with
        | Not_available -> defer t live generation r
        | Refusal reason -> finish t r (Refused reason)
        | Question (invitation,context) ->
          if current t r then finish t r (Capture (invitation,context))
          else false)
;;

let discover_keeper t ~sw live keeper =
  match t.hooks.io.run (fun () -> Store.pending_for t.store ~keeper) with
  | Error error -> report t ~keeper (Store.describe error)
  | Ok rows ->
    List.iter (fun r -> protect t ~keeper (fun () -> reconcile t ~sw live r)) rows;
    (* An old lifetime cannot enter the current Keeper's mailbox or hold
       back its receipts. A delivery in the same lifetime remains ordered. *)
    let current = t.hooks.active_trace ~keeper in
    let visible (row : Store.row) = Option.equal String.equal current (Some row.input.trace) in
    let mine = List.filter visible rows in
    (* The webhook is opaque about the discussion. Resolve the first
       unsealed ticket per installation, even if deferred. Panel and
       return outputs can belong to the same conversation. *)
    let stations = Hashtbl.create 4 in
    List.iter (fun (r : Store.row) ->
      match r.input.source with
      | Panel_delivery p when r.phase = Awaiting_snapshot
           && not (Hashtbl.mem stations p.installation) ->
        Hashtbl.add stations p.installation ();
        capture t ~sw live ~installation:p.installation r
      | Panel_delivery _ | Panel _ | Thought _ -> ()) mine;
    (match Store.ready_in_order mine with
     | [] -> ()
     | r :: _ ->
       let owner = keeper, r.input.trace in
       if not (Hashtbl.mem live.delivering owner) then
         launch t ~sw ~keeper live.delivering owner () (fun () -> deliver t r));
    if List.exists (fun (r : Store.row) -> r.phase = Waiting) mine then
      fill t ~sw live keeper
;;

let discover t ~sw live =
  match t.hooks.io.run (fun () -> Store.owners t.store) with
  | Error error -> report t (Store.describe error)
  | Ok owners ->
    List.iter (fun keeper ->
      protect t ~keeper (fun () -> discover_keeper t ~sw live keeper)) owners
;;

let start ~sw store hooks =
  let t = { store; hooks; requested = Atomic.make false; generation = Atomic.make 0;
            work = Eio.Semaphore.make 0 } in
  Eio.Switch.check sw;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run ~name:"keeper-forks" (fun sw ->
      let live = { writers = Hashtbl.create 16; delivering = Hashtbl.create 16;
                   observing = Hashtbl.create 16; capturing = Hashtbl.create 16;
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
