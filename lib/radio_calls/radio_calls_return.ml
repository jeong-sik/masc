module Database = Radio_store.Database
module Laws = Radio_calls_laws

open Result.Syntax

type visit = { number : int; pending : bool }
type t = visit option Atomic.t

let create () = Atomic.make None

(* Only the authenticated host publishes visits. Notification never
   competes for the database with the call that brought the host back. *)
let rec notify t number =
  let known = Atomic.get t in
  match known with
  | Some visit when visit.number >= number -> false
  | Some _ | None ->
    if Atomic.compare_and_set t known (Some { number; pending = true }) then true
    else notify t number

let current t ~generation ~connected seen =
  connected () && Atomic.get t == seen &&
  match seen with
  | None -> true
  | Some visit -> visit.number = generation ()

let plan t ~generation ~connected seen db =
  let pending = match seen with Some visit -> visit.pending | None -> false in
  let+ live = if pending then Radio_store.Mode.on_air db else Ok false in
  Laws.before_batch (current t ~generation ~connected seen) pending live

(* Use the sender's serial loop for the one commit per connection. The
   writer can wait behind a settings change or a playout cut. Check both
   the mode and the connection again once we own it. *)
let reconsider t db ~generation ~connected ~now =
  let seen = Atomic.get t in
  let inspect = plan t ~generation ~connected seen in
  let* action = match seen with
    | None | Some { pending = false; _ } -> inspect db
    | Some { pending = true; _ } -> Database.snapshot db inspect in
  match action with
  | No_controller -> Ok false
  | Select_calls -> Ok true
  | Reconsider ->
    let result = Database.transaction db (fun writer ->
      let* action = inspect (Database.reading writer) in
      match action with
      | No_controller | Select_calls -> Ok false
      | Reconsider ->
        let+ () = Radio_store.Signals.masc_is_back writer ~now:(now ()) in
        true) in
    let committed = match result with Ok applied -> applied | Error _ -> false in
    let latest = Atomic.get t in
    (match latest with
     | None -> ()
     | Some visit ->
       let pending = Laws.after_batch visit.pending committed (latest == seen) in
       if pending <> visit.pending then
         ignore (Atomic.compare_and_set t latest (Some { visit with pending })));
    result

(* A call selected before disconnection may wait behind another writer.
   Recheck before reservation. Non-live work can continue in rehearsal. *)
let may_send t db ~generation ~connected =
  let+ next = plan t ~generation ~connected (Atomic.get t) db in
  match next with
  | Select_calls -> true
  | No_controller | Reconsider -> false
