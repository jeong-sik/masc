module Database = Radio_store.Database
module Json = Addon_records.Json
module Kinds = Radio_signals_laws
module Laws = Radio_calls_laws
module Letter = Radio_calls_letter
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

open Result.Syntax

type t = { workspace : string; port : int; installation : string }

type ended =
  | Not_now
  | Too_late
  | Called of { outcome : Laws.outcome; counts : bool; trouble : string option }

(* -- One request. -- *)

let longest_key = 4096
let most = 2048
let patience ~tried = if tried then 20.0 else 5.0

let key ~workspace ~installation ~output =
  (* Recheck the whole private path from the workspace on each attempt.
     A parent of the output folder may have been replaced since installation. *)
  let path = List.fold_left Filename.concat workspace
      [ "secrets"; "lane-webhooks"; installation; output; "signing" ] in
  let ownership_root = workspace and owner_uid = Unix.geteuid () in
  (* Reject oversized files before allocating their contents. Check the
     actual read against the same descriptor metadata, including its mode. *)
  match Fs_compat.observe_owned_regular_file ~owner_uid ~ownership_root path with
  | Error _ -> Error "cannot read the private signing key"
  | Ok None -> Error "nobody made a key for this output"
  | Ok (Some seen) when seen.permissions land 0o077 <> 0 || seen.file_size < 1 || seen.file_size > longest_key ->
    Error "invalid private signing key"
  | Ok (Some seen) ->
    match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid ~single_link:true ~ownership_root path with
    | Ok (Some file) when Fs_compat.equal_owned_regular_file_snapshot seen file.snapshot -> Ok file.content
    | Error _ | Ok (None | Some _) -> Error "could not confirm the private signing key"

let check_key ~workspace ~installation ~output =
  let+ _ = key ~workspace ~installation ~output in
  ()

let status = function
  | 202 -> Laws.S_kept
  | 400 | 409 -> Laws.S_refused
  | _ -> Laws.S_another

let receipt ~event body =
  match Json.of_string body with
  | Ok (`Assoc said) when Option.is_none (Json.repeated (List.map fst said)) ->
    (match Signal.text_in said "state", Signal.text_in said "event_id" with
     | Some ("retained" | "already_retained"), Some name ->
       if String.equal name event then Laws.T_own else if String.equal name "" then Laws.T_none else Laws.T_other
     | (Some _ | None), (Some _ | None) -> Laws.T_none)
  | Ok (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | Error _ -> Laws.T_none

let answered ~event (reply : Masc_http_client.response) =
  Laws.A_said (status reply.status, receipt ~event reply.body), Printf.sprintf "MASC answered %d" reply.status

let ask t ~key ~completed ({ output; body; event } : Letter.t) =
  let signature = Digestif.SHA256.(to_hex (hmac_string ~key body)) in
  match
    Masc_http_client.request_with_completion ~completed ~max_body_bytes:most ~method_:`POST
      ~url:(Printf.sprintf "http://127.0.0.1:%d/api/v1/lane-webhooks/%s/%s" t.port t.installation output)
      ~headers:[ "Content-Type", "application/json"; "X-MASC-Signature", "sha256=" ^ signature ] ~body ()
  with
  | Ok reply -> answered ~event reply
  | Error failure ->
    let answer = match Masc_http_client.reach_of_failure failure with
      | Masc_http_client.Not_sent -> Laws.A_no_line
      | Masc_http_client.Maybe_sent -> Laws.A_nothing in
    answer, Masc_http_client.failure_to_string failure

let post t ~completed (letter : Letter.t) =
  match key ~workspace:t.workspace ~installation:t.installation ~output:letter.output with
  | Error reason -> Laws.A_no_line, reason
  | Ok key -> ask t ~key ~completed letter

(* -- What becomes of the signal. -- *)

let refused = "rejected_or_unconfigured"

(* When it is of no use any more. *)
let useless_from (kept : Signal.kept) =
  if kept.signal.sg_call.cl_kind <> Kinds.Shift_prepare then None
  else
    match List.assoc_opt "slot_start" kept.payload with
    | Some (`Int start) -> Some (Float.of_int start)
    | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None -> None

let give_up db (kept : Signal.kept) =
  let+ interrupted = Signals.interrupt db kept Expired in
  if interrupted then Too_late else Not_now

type check =
  Database.writing -> Signal.kept -> at:float -> (Laws.instruction, string) result

type review = {
  action : Laws.instruction;
  publish : unit -> unit;
}

type inspect =
  Database.writing -> Signal.kept -> at:float -> (review, string) result

type start =
  | Goes of Signal.kept * Letter.t * float option
  | Ends of ended

let unchanged (seen : Signal.kept) (known : Signal.kept) =
  String.equal seen.binding known.binding && Option.equal String.equal seen.back known.back &&
  Float.equal seen.created_at known.created_at &&
  seen.signal.sg_call.cl_kind = known.signal.sg_call.cl_kind &&
  seen.signal.sg_attempts = known.signal.sg_attempts && Kinds.may_send seen.signal known.signal

let reserve db t (known : Signal.kept) =
  let* letter = Letter.write ~installation:t.installation known in
  let+ claimed = Signals.claim db known in
  if claimed then Goes (known, letter, useless_from known) else Ends Not_now

let recheck db t (known : Signal.kept) ~action ~at =
  (* The assignment check may have expired an invitation or postponed the
     call. Read it back before claiming the immutable wire and payload. *)
  let read = Database.reading db in
  let* fresh = Signal.find read known.id in
  match fresh with
  | None -> Ok (Ends Not_now)
  | Some latest ->
    let* on_air = Radio_store.Mode.on_air read in
    let call = latest.signal.sg_call in
    let live = not (Kinds.live_only call.cl_kind) || on_air in
    let current = unchanged known latest && known.payload = latest.payload &&
      live && latest.next_attempt_at <= at in
    let story = call.cl_kind = Kinds.Break_due && call.cl_story in
    match Laws.release_call action current story latest.signal.sg_unsent with
    | Leave -> Ok (Ends Not_now)
    | Original -> reserve db t latest
    | Without_story -> reserve db t (Signal.without_story latest)

let start db t (seen : Signal.kept) ~check ~now =
  Database.transaction db (fun db ->
    let unchanged_effect start = start, Fun.id in
    let* known = Signal.find (Database.reading db) seen.id in
    let* on_air = Radio_store.Mode.on_air (Database.reading db) in
    let at = now () in
    match known with
    | Some kept when unchanged seen kept && (on_air || not (Kinds.live_only kept.signal.sg_call.cl_kind)) ->
      (match useless_from kept with
       | Some instant when instant <= at ->
         let+ ended = give_up db kept in
         unchanged_effect (Ends ended)
       | Some _ | None ->
         match check with
         | None -> Result.map unchanged_effect (reserve db t kept)
         | Some _ when kept.next_attempt_at > at -> Ok (unchanged_effect (Ends Not_now))
         | Some inspect ->
           let* { action; publish } = inspect db kept ~at in
           let+ start = recheck db t kept ~action ~at in
           start, publish)
    | Some _ | None -> Ok (unchanged_effect (Ends Not_now)))

let record db (kept : Signal.kept) ~event ~reconnected ~at outcome =
  Database.transaction db (fun db ->
    let failed failure = Result.map (fun () -> false) (Signals.failed db kept.id failure ~at) in
    match outcome with
    | Laws.O_arrived -> Signals.delivered db kept.id ~receipt:event ~at
    | Laws.O_refused -> failed (Signals.Refused refused)
    | Laws.O_taken_for_another | Laws.O_unknown | Laws.O_never_left ->
      let free = Laws.unsent_yet kept.signal.sg_unsent outcome in
      let never_left = if free then Some kept.signal.sg_attempts else None in
      failed (Signals.Lost { reconnected = reconnected (); never_left }))

type transmission = Preempted | Deadline | Timed_out | Answer of Laws.answer * string

(* The transport can return while a watcher is waking. Prefer the
   answer in either order. With no answer a committed preemption
   already owns the outcome, so there is no timeout to charge. *)
let combine first last =
  match first, last with
  | Answer _, (Preempted | Deadline | Timed_out | Answer _) -> first
  | (Preempted | Deadline | Timed_out), Answer _ -> last
  | Preempted, (Preempted | Deadline | Timed_out)
  | (Deadline | Timed_out), Preempted -> Preempted
  | (Deadline | Timed_out), (Deadline | Timed_out) -> first

(* A nested race checks its parent's cancellation before returning
   its own winner. Arm the one request window here, including the
   HTTP timeout, instead of nesting it in the client. Install the
   watchers before starting any work on the line. *)
let transmit clock t letter ~tried ~left ~stop =
  let window = patience ~tried in
  let delay, on_expiry = match left with
    | Some remaining when remaining <= window -> remaining, Deadline
    | None | Some _ -> window, Timed_out in
  let timer () = Eio.Time.sleep clock delay; on_expiry in
  let received, completed = Eio.Promise.create () in
  let send () =
    Eio.Fiber.check ();
    let answer, trouble = post t ~completed letter in
    Answer (answer, trouble) in
  let run () =
    if delay <= 0. then Deadline
    else match stop with
      | Some stop when Eio.Promise.is_resolved stop -> Preempted
      | Some stop ->
        let stopped () = Eio.Promise.await stop; Preempted in
        Eio.Fiber.any ~combine [ timer; stopped; send ]
      | None -> Eio.Fiber.any ~combine [ timer; send ] in
  (* All transport fibers have finished here. A body can have passed the
     reader's checks just before cancellation of its client-scope watcher.
     Keep the caller's own cancellation outside this recovery path. *)
  match run () with
  | Answer _ as answer -> answer
  | (Preempted | Deadline | Timed_out) as interrupted ->
    match Eio.Promise.peek received with
    | None -> interrupted
    | Some reply ->
      let answer, trouble = answered ~event:letter.event reply in
      Answer (answer, trouble)

let send_reserved clock t ~retry letter =
  match transmit clock t letter ~tried:retry ~left:None ~stop:None with
  | Answer (answer, _) -> Laws.learned answer
  | Timed_out | Deadline | Preempted -> Laws.O_unknown

let send clock db t ~now ~connections ~check ~stop (kept : Signal.kept) =
  let* start, publish = start db t kept ~check ~now in
  publish ();
  match start with
  | Ends ended -> Ok ended
  | Goes (kept, letter, until) ->
    let before = connections () in
    let stop = if Kinds.preparation kept.signal.sg_call then stop else None in
    let finish answer trouble =
      let outcome = Laws.learned answer in
      let crossed = connections () <> before in
      (* A return can be committed while a failed request is waiting
         for the writer. Check again inside that writer before setting
         its next attempt. A receipt always wins regardless of return. *)
      let reconnected () = crossed || connections () <> before in
      (* Preemption can win the lock after the HTTP response arrives.
         Cancellation may interrupt the request, but must not discard
         the outcome while its transaction waits behind the sender. *)
      let* counts = Eio.Cancel.protect (fun () ->
        record db kept ~event:letter.event ~reconnected ~at:(now ()) outcome)
        |> Result.map_error (fun why -> "could not record the radio call outcome: " ^ why) in
      Ok (Called { outcome; counts; trouble = (if outcome = Laws.O_arrived then None else Some trouble) }) in
    let left = Option.map (fun instant -> instant -. now ()) until in
    match transmit clock t letter ~tried:(kept.signal.sg_attempts > 0) ~left ~stop with
    | Preempted -> Ok Not_now
    | Deadline -> Database.transaction db (fun db -> give_up db kept)
    | Timed_out -> finish Laws.A_nothing "MASC did not answer the radio call before its timeout"
    | Answer (answer, trouble) -> finish answer trouble

let plain (check : check) db kept ~at =
  let+ action = check db kept ~at in
  { action; publish = Fun.id }

let deliver clock db t ~now ~connections ?check ?stop kept =
  send clock db t ~now ~connections ~check:(Option.map plain check) ~stop kept

let inspected clock db t ~now ~connections ~check ~stop kept =
  send clock db t ~now ~connections ~check:(Some check) ~stop:(Some stop) kept
