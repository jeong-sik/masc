module Cards = Radio_store.Cards
module Database = Radio_store.Database
module Instant = Radio_store.Instant
module Laws = Radio_notes_laws
module Notes = Radio_store.Notes
module Picks = Radio_searches_laws

open Result.Syntax

(* The same recording may have different video covers. The identity
   is complete only with both components, either of which may be absent. *)
module Song = struct
  type t = Cards.song
  let compare left right =
    let number (song : t) = Option.map Radio_recording.isrc_to_string song.code in
    match Option.compare String.compare (number left) (number right) with
    | 0 -> Option.compare String.compare left.video right.video
    | order -> order
end

module Interest = Set.Make (Song)
module Previous = Map.Make (Song)

type t = {
  notes : Notes.t;
  requested : Cards.song list Atomic.t;
  held : Laws.pause Previous.t Atomic.t;
  wake : (unit Eio.Promise.t * unit Eio.Promise.u) Atomic.t;
  running : bool Atomic.t;
}

let create notes =
  { notes; requested = Atomic.make []; held = Atomic.make Previous.empty;
    wake = Atomic.make (Eio.Promise.create ()); running = Atomic.make false }

let request t songs =
  let same a b = Song.compare a b = 0 in
  let first = Picks.listed same 3 songs [] in
  let rec add () =
    let before = Atomic.get t.requested in
    let next = Picks.listed same 24 first before in
    if not (Atomic.compare_and_set t.requested before next) then add () in
  if not (List.is_empty first) then (
    add ();
    let _, signal = Atomic.exchange t.wake (Eio.Promise.create ()) in
    Eio.Promise.resolve signal ())

let agenda t db ~now =
  let* at = Instant.exact "song notes" now in
  let+ scheduled = Cards.scheduled db ~now in
  let songs = Atomic.get t.requested @ scheduled in
  at, songs, Interest.of_list songs

let activity t db ~now =
  let+ at, _, active = agenda t db ~now in
  let prior = Atomic.get t.held in
  fun song -> Laws.progress (Interest.mem song active) at (Previous.find_opt song prior)

let recent t db ~channel ~now =
  let* activity = activity t db ~now in
  Cards.recent t.notes db ~channel ~now ~activity

let lookup t db ~now ~whole id =
  let* activity = activity t db ~now in
  Cards.lookup t.notes db ~now ~activity ~whole id

let next t db ~now =
  let+ at, songs, active = Database.snapshot db (fun db -> agenda t db ~now) in
  let kept = Previous.filter (fun song _ -> Interest.mem song active) (Atomic.get t.held) in
  Atomic.set t.held kept;
  List.find_opt (fun song -> Laws.due at (Previous.find_opt song kept)) songs

type outcome =
  | Valid_until of float
  | Unanswered of string
  | Malformed of string

let retry = 60.

let finish t ~finished ~report song result =
  let* completed = Instant.exact "song notes completion" finished in
  let+ retry_at = Instant.exact "song notes retry" (finished +. retry) in
  let pause = match result with
    | Valid_until expiry ->
      (match Instant.exact "song notes expiry" expiry with
       | Ok at -> Laws.settle completed retry_at (Some at)
       | Error reason -> report reason; Laws.Invalid)
    | Unanswered reason -> report reason; Laws.settle completed retry_at None
    | Malformed reason -> report reason; Laws.Invalid in
  Atomic.set t.held (Previous.add song pause (Atomic.get t.held))

let wait clock wake =
  match Eio.Time.with_timeout clock 10. (fun () -> Ok (Eio.Promise.await wake)) with
  | Ok () | Error `Timeout -> ()

let run t db ~clock ~now ~collect ~report =
  let rec loop () =
    let wake = fst (Atomic.get t.wake) in
    let at = now () in
    (* No database snapshot covers the network wait. Only this loop
       modifies the retry map. Station calls can enqueue at any time. *)
    (match next t db ~now:at with
     | Error reason -> report reason; Eio.Time.sleep clock retry
     | Ok None -> wait clock wake
     | Ok (Some song) ->
       let result = collect t.notes ~now:at song in
       let finished = now () in
       match finish t ~finished ~report song result with
       | Ok () -> Eio.Fiber.yield ()
       | Error reason -> report reason; Eio.Time.sleep clock retry);
    loop () in
  if not (Atomic.compare_and_set t.running false true) then Error "Song notes already have a reader"
  else Fun.protect ~finally:(fun () -> Atomic.set t.running false) (fun () ->
    let* () = Notes.forget t.notes ~now:(now ()) in
    loop ())
