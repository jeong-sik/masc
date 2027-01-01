module Config = Radio_station.Config
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_retakes_laws
module Mode = Radio_store_mode
module Script = Radio_store_script
module Scripts = Radio_scripts_laws
module Verdict = Radio_store_script_verdict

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

type attempt = {
  owner : t;
  copy : Script.kept;
  consent : Verdict.recording_consent;
  mutable ended : bool;
}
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

let invalid_recording_approval = "invalid_recording_approval"

let withdraw_invalid writer ~at id =
  let* withdrawn = Script.withdraw writer id ~reason:invalid_recording_approval ~at in
  if withdrawn then Ok () else Error "The invalid recording approval could not be withdrawn"

type selection = { at : float; ready : Script.kept list; invalid : string list }

(* Only an invalid head yields its place. Preserve the current listener priority.
   A pending handoff, a delayed retry or an active reader keeps it. *)
let select t ~channels ~now db =
  let* live = Mode.on_air db in
  let* pending = Script.outstanding db () in
  let at = now () in
  let* instant = Instant.exact "recording clock" at in
  let scripts = List.map (fun (row : Script.kept) -> row.script) (Script.listeners_first pending) in
  let approved = List.fold_left (fun ids (row : Script.kept) ->
      if Scripts.to_record row.script then Slots.add (key row) () ids else ids) Slots.empty pending in
  let slots = Mutex.protect t.guard (fun () ->
    t.slots <- Slots.filter (fun id row -> row.stage <> Idle || Slots.mem id approved) t.slots;
    t.slots) in
  let rec scan ready invalid = function
    | [] -> Ok { at; ready = List.rev ready; invalid = List.rev invalid }
    | (row : Script.kept) :: rest ->
      let selected = live && List.mem row.channel channels && Slots.mem (key row) approved in
      let first = selected && Scripts.at_the_head scripts row.script in
      if not first then scan ready invalid rest
      else
        let* status = Verdict.recording_status db row in
        match status with
        | Invalid -> scan ready (row.script.sc_id :: invalid) rest
        | Pending _ | Not_approved -> scan ready invalid rest
        | Authorized _ ->
          let slot = Option.value (Slots.find_opt (key row) slots) ~default:idle in
          let ready = if due slot ~live ~first ~at:instant row then row :: ready else ready in
          scan ready invalid rest in
  scan [] [] pending

let candidates t ~channels ~now =
  let read = select t ~channels ~now in
  let* observed = Database.snapshot t.db read in
  match observed.invalid with
  | [] -> Ok observed.ready
  | _ :: _ ->
    (* Finish the snapshot before taking the writer. The mode, order,
       revision and verdict can all change while the writer waits. *)
    Database.transaction t.db (fun writer ->
      let rec settle () =
        let* fresh = read (Database.reading writer) in
        match fresh.invalid with
        | [] -> Ok fresh.ready
        | _ :: _ ->
          let* () = Masc_result_list.iter (withdraw_invalid writer ~at:fresh.at) fresh.invalid in
          (* Withdrawing a listener request can change which song gives way. *)
          settle () in
      settle ())

(* The same words and decision may have acquired a different invitation
   or patch round while the reader was busy. *)
let standing db (original : Script.kept) =
  let* found = Script.find db original.script.sc_id in
  match found with
  | Some kept when kept.script = original.script && kept.version = original.version &&
                   String.equal kept.channel original.channel && Scripts.to_record kept.script ->
    let* first = Script.at_the_head db kept in
    let+ status = Verdict.recording_status db kept in
    Some (first, status)
  | None | Some _ -> Ok None

let claim t ~now copy =
  Database.serialized t.db (fun () ->
    let* live, checked = Database.snapshot t.db (fun db ->
      let* live = Mode.on_air db in
      let+ checked = standing db copy in
      live, checked) in
    let+ at = Instant.exact "recording start" (now ()) in
    let id = key copy in
    Mutex.protect t.guard (fun () ->
      let slot = get t id in
      match checked with
      | Some (first, Verdict.Authorized consent) when due slot ~live ~first ~at copy ->
        put t id { slot with stage = Recording };
        Some { owner = t; copy; consent; ended = false }
      | None | Some (_, (Authorized _ | Invalid | Pending _ | Not_approved)) -> None))

type disposition = Publish | Withdraw_invalid | Ignore

let disposition attempt db =
  let t = attempt.owner in
  if db != t.db then Error "A recording belongs to its station"
  else
    Database.serialized db (fun () ->
      let* live = Mode.on_air db in
      let+ checked = if live then standing db attempt.copy else Ok None in
      Mutex.protect t.guard (fun () ->
        let stage = (get t (key attempt.copy)).stage in
        if attempt.ended then Ignore
        else match checked with
          | Some (true, Verdict.Authorized consent) ->
            if Laws.may_finish stage (Verdict.same_consent attempt.consent consent) then Publish else Ignore
          | Some (true, Invalid) when Laws.working stage -> Withdraw_invalid
          | None | Some (false, _) | Some (true, (Invalid | Pending _ | Not_approved)) -> Ignore))

let current attempt db =
  let+ decision = disposition attempt db in
  match decision with Publish -> true | Withdraw_invalid | Ignore -> false

let inspect attempt read =
  Database.snapshot attempt.owner.db (fun db ->
    let* valid = current attempt db in
    if valid then read db attempt.copy else Ok None)

let commit attempt ~now work =
  Database.transaction attempt.owner.db (fun writer ->
    let at = now () in
    let* _ = Instant.exact "recording commit" at in
    let* decision = disposition attempt (Database.reading writer) in
    match decision with
    | Publish -> Result.map Option.some (work writer ~at attempt.copy)
    | Ignore -> Ok None
    | Withdraw_invalid ->
      let+ () = withdraw_invalid writer ~at attempt.copy.script.sc_id in
      None)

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
