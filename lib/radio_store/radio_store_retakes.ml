module Config = Radio_station.Config
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_retakes_laws
module Mode = Radio_store_mode
module Script = Radio_store_script
module Scripts = Radio_scripts_laws

open Result.Syntax

module Slots = Map.Make (struct
  type t = string * int
  let compare = Stdlib.compare
end)

type slot = {
  stage : Laws.stage;
  failures : int;
  due : int;
  refusal : string option;
}

type t = {
  db : Database.t;
  guard : Mutex.t;
  mutable slots : slot Slots.t;
}

type attempt = { owner : t; copy : Script.kept; mutable ended : bool }
type outcome = Settled | Retry of string

let create db = { db; guard = Mutex.create (); slots = Slots.empty }

(* The approval is durable. Only pauses and active readings belong to
   this station process. Never do I/O or wait for the database with
   [guard] held. A cancelled reader must still be able to give up its turn. *)
let idle = { stage = Laws.Idle; failures = 0; due = 0; refusal = None }
let key (kept : Script.kept) = kept.script.sc_id, kept.script.sc_revision
let get t id = Option.value (Slots.find_opt id t.slots) ~default:idle
let remove t id = t.slots <- Slots.remove id t.slots
let put t id row = t.slots <- Slots.add id row t.slots

let refusal t (kept : Script.kept) =
  if not (Scripts.to_record kept.script) then None
  else Mutex.protect t.guard (fun () -> (get t (key kept)).refusal)

let decide t change =
  Database.serialized t.db (fun () ->
    let+ answer, kept = change t.db in
    let id = key kept in
    Mutex.protect t.guard (fun () ->
      let stage = Laws.reset (get t id).stage in
      if stage = Idle then remove t id else put t id { idle with stage });
    answer)

let due slot ~live ~first ~at (kept : Script.kept) =
  Laws.due slot.stage live first (Scripts.to_record kept.script) slot.due at

let candidates t ~channels ~now =
  Database.serialized t.db (fun () ->
    let* live, pending = Database.snapshot t.db (fun db ->
      let* live = Mode.on_air db in
      let+ pending = Script.outstanding db () in
      live, pending) in
    let+ at = Instant.exact "recording clock" (now ()) in
    let scripts = List.map (fun (row : Script.kept) -> row.script) (Script.listeners_first pending) in
    let approved = List.fold_left (fun ids (row : Script.kept) ->
        if Scripts.to_record row.script then Slots.add (key row) () ids else ids) Slots.empty pending in
    let slots = Mutex.protect t.guard (fun () ->
      t.slots <- Slots.filter (fun id row -> row.stage <> Idle || Slots.mem id approved) t.slots;
      t.slots) in
    List.filter (fun (row : Script.kept) ->
      List.mem row.channel channels && Slots.mem (key row) approved &&
      let first = Scripts.at_the_head scripts row.script in
      let slot = Option.value (Slots.find_opt (key row) slots) ~default:idle in
      due slot ~live ~first ~at row) pending)

(* A candidate may have waited while the previous invitation was
   replaced. Match the decision and the copy, not just the script id. *)
let unchanged db (original : Script.kept) =
  let* found = Script.find db original.script.sc_id in
  match found with
  | Some kept when kept.script = original.script && kept.version = original.version &&
                   String.equal kept.channel original.channel && Scripts.to_record kept.script ->
    Script.at_the_head db kept
  | None | Some _ -> Ok false

let claim t ~now copy =
  Database.serialized t.db (fun () ->
    let* live, first = Database.snapshot t.db (fun db ->
      let* live = Mode.on_air db in
      let+ first = unchanged db copy in
      live, first) in
    let+ at = Instant.exact "recording start" (now ()) in
    let id = key copy in
    Mutex.protect t.guard (fun () ->
      let slot = get t id in
      if not (due slot ~live ~first ~at copy) then None
      else begin
        put t id { slot with stage = Recording };
        Some { owner = t; copy; ended = false }
      end))

let current attempt db =
  let t = attempt.owner in
  if db != t.db then Error "A recording belongs to its station"
  else
    Database.serialized db (fun () ->
      let* live = Mode.on_air db in
      let+ same = if live then unchanged db attempt.copy else Ok false in
      Mutex.protect t.guard (fun () ->
        not attempt.ended && Laws.may_finish (get t (key attempt.copy)).stage same))

let inspect attempt read =
  Database.snapshot attempt.owner.db (fun db ->
    let* valid = current attempt db in
    if valid then read db attempt.copy else Ok None)

let commit attempt ~now work =
  Database.transaction attempt.owner.db (fun writer ->
    let at = now () in
    let* _ = Instant.exact "recording commit" at in
    let* valid = current attempt (Database.reading writer) in
    if valid then Result.map Option.some (work writer ~at attempt.copy) else Ok None)

let postpone ~base ~at slot refusal =
  let limit = Config.speech_retry_limit in
  if base <= 0 || base > limit then Error "Invalid speech retry interval"
  else
    let failures = Laws.failures limit slot.failures in
    let seconds = Laws.pause base limit failures in
    let+ due = Instant.exact "next recording" (at +. float_of_int seconds) in
    { stage = Idle; failures; due; refusal }

let release attempt =
  let t = attempt.owner in
  Mutex.protect t.guard (fun () ->
    if not attempt.ended then begin
      remove t (key attempt.copy);
      attempt.ended <- true
    end)

let finish attempt ~retry_seconds ~now = function
  | Ok Settled -> Ok true
  | (Ok (Retry _) | Error _) as result ->
    let t = attempt.owner and id = key attempt.copy in
    let previous = Mutex.protect t.guard (fun () -> get t id) in
    let* () =
      if not (Laws.working previous.stage) then Ok ()
      else
        (* A settings read can yield. Never do it under the lock or
           on a path that has no pause. A new decision may arrive
           during the read, so check ownership again before saving. *)
        let reason = match result with Ok (Retry why) -> Some why | Ok Settled | Error _ -> None in
        let base = retry_seconds () in
        let+ waiting = postpone ~base ~at:(now ()) previous reason in
        Mutex.protect t.guard (fun () ->
          if Laws.working (get t id).stage then begin
            put t id waiting;
            attempt.ended <- true
          end) in
    Result.map (Fun.const false) result

let run t ~now ~retry_seconds copy record =
  let* chosen = claim t ~now copy in
  match chosen with
  | None -> Ok false
  | Some attempt ->
    Fun.protect ~finally:(fun () -> release attempt) (fun () ->
      let result = record attempt in
      finish attempt ~retry_seconds ~now result)
