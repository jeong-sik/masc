module Db = Addon_database
module Unread = Radio_store_unread

type owner = Fiber of Eio.Private.Fiber_context.t | Thread of int

module Page = struct
  type lookup = {
    request : string;
    channel : string;
    presenter : string;
    programme : string;
    controller : int;
    query : string;
    created_at : float;
    updated_at : float;
  }
  type recording = {
    id : Radio_station.Track.t;
    address : string;
    artist : string;
    title : string;
    seconds : int;
    file : string option;
  }
  type choice = { choice_id : string; recording : recording }
end

type t = {
  sql : Db.db;
  serial : Cross_context_mutex.t;
  owner : owner option Atomic.t;
  mutable unread : Unread.t;
  mutable pages : (Page.lookup * Page.choice list) list;
}

type writing = { file : t; mutable over : bool; mutable staged : Unread.t }

open Result.Syntax

(* A settings read can suspend after BEGIN. Other operations on this
   connection must wait until COMMIT or ROLLBACK, including ordinary
   reads outside a transaction. Queries made by the transaction itself
   already hold the connection. A fiber-local binding would be inherited
   by children and could let them see their parent's uncommitted rows. *)
let caller () =
  match Effect.perform Eio.Private.Effects.Get_context with
  | context -> Fiber context
  | exception Effect.Unhandled Eio.Private.Effects.Get_context -> Thread (Thread.id (Thread.self ()))

let owns who db = match who, Atomic.get db.owner with
  | Fiber current, Some (Fiber active) -> current == active
  | Thread current, Some (Thread active) -> Int.equal current active
  | Fiber _, (Some (Thread _) | None) | Thread _, (Some (Fiber _) | None) -> false

let using db work =
  let who = caller () in
  if owns who db then work db.sql
  else
    Cross_context_mutex.with_lock db.serial (fun () ->
      Atomic.set db.owner (Some who);
      Fun.protect ~finally:(fun () -> Atomic.set db.owner None) (fun () -> work db.sql))

let serialized db work = using db (fun _ -> work ())

let close_file db = ignore (Sqlite3.db_close db : bool)
let close db = using db close_file

let handle sql =
  { sql; serial = Cross_context_mutex.create (); owner = Atomic.make None;
    unread = Unread.empty; pages = [] }

let connect ~state ~durable = Result.map handle (Radio_store_files.station ~state ~durable)
let archive ~state = Result.map handle (Radio_store_files.archive ~state)

let open_ ~state = connect ~state ~durable:false
let open_for_playout ~state = connect ~state ~durable:true

let snapshot db act =
  using db (fun sql -> Db.caught (fun () -> Db.within sql "BEGIN" (fun _ -> act db)))

let transaction db act =
  using db (fun sql ->
    let writing = { file = db; over = false; staged = db.unread } in
    let run _ =
      let* answer = act writing in
      if writing.over then Error "A failed recording trial invalidated the transaction" else Ok answer in
    let+ answer = Fun.protect ~finally:(fun () -> writing.over <- true) (fun () ->
      Db.caught (fun () -> Db.within sql "BEGIN IMMEDIATE" run)) in
    (* A receipt and its controller become visible at the same commit.
       Failed commits never advance this connection's in-memory state. *)
    db.unread <- writing.staged;
    answer)

let reading writing = writing.file
let rows db sql values read = using db (fun file -> Db.caught (fun () -> Db.rows file sql values read))

let writable writing =
  if not (owns (caller ()) writing.file) then Error "a change belongs to the caller that opened its transaction"
  else if writing.over then Error "the transaction of this change is over"
  else Ok ()

(* A reply can change its position when linked to its question. A
   scheduling refusal undoes those rows and the corresponding receipts
   while the clock and the approval are still held by this writer. *)
let trial writing work =
  let* () = writable writing in
  let sql = writing.file.sql and before = writing.staged in
  let run () =
    let* () = Db.run sql "SAVEPOINT radio_queue" in
    let* result = work () in
    let* () = match result with
      | Ok _ -> Ok ()
      | Error _ ->
        let+ () = Db.run sql "ROLLBACK TO radio_queue" in
        writing.staged <- before in
    let+ () = Db.run sql "RELEASE radio_queue" in
    result in
  (* A failed SQL operation is never a scheduling refusal. Even if a
     caller handles the failure, no partial queue can reach COMMIT. *)
  match run () with
  | Ok _ as result -> result
  | Error _ as error -> writing.over <- true; error
  | exception exn -> writing.over <- true; raise exn

let change writing sql values =
  let* () = writable writing in
  Db.caught (fun () -> Db.change writing.file.sql sql values)

let edit_invitations writing update =
  let+ () = writable writing in
  let changed, result = update writing.staged in
  writing.staged <- changed;
  result

let invitations writing update =
  edit_invitations writing (fun current -> update current, ())

let observe db update =
  serialized db (fun () -> db.unread <- update db.unread)

let fresh_token db =
  Result.bind (rows db "SELECT lower(hex(randomblob(32)))" [] (fun row -> Db.text_at row 0)) Db.only

let fresh_id writing = fresh_token (reading writing)

(* Delivery is an observation of a complete reply, outside the transaction
   that selected the songs. A reopened station starts without those replies. *)
module Request_pages = struct
  include Page
  module Ids = Set.Make (String)

  let offer db recording =
    let+ choice_id = fresh_token db in
    { choice_id; recording }

  let controller db = serialized db (fun () -> Unread.controller db.unread)

  let delivered db lookup choices ~pending =
    serialized db (fun () ->
      if lookup.controller = Unread.controller db.unread then (
        let pending = Ids.of_list pending in
        let retain (other, _) =
          other.controller = lookup.controller
          && (other.channel <> lookup.channel || Ids.mem other.request pending)
          && (other.request <> lookup.request || other.presenter <> lookup.presenter) in
        let kept = List.filter retain db.pages in
        db.pages <- match choices with [] -> kept | _ :: _ -> (lookup, choices) :: kept))

  let confirms db lookup ~choice_id recording =
    let selected = { choice_id; recording } in
    serialized db (fun () ->
      lookup.controller = Unread.controller db.unread
      && List.exists (fun (key, choices) -> key = lookup && List.mem selected choices) db.pages)
end

let meta db key =
  let* found = rows db "SELECT value FROM meta WHERE key = ?" [ Db.text key ] (fun row -> Db.text_at row 0) in
  Ok (List.nth_opt found 0)

let set_meta db key value =
  Result.map ignore
    (change db "INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
       [ Db.text key; Db.text value ])
