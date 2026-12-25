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

let key t ~output =
  let folder = List.fold_left Filename.concat t.workspace [ "secrets"; "lane-webhooks"; t.installation; output ] in
  let* key = Radio_station.File.secret (Filename.concat folder "signing") ~most:longest_key in
  Option.to_result key ~none:"nobody made a key for this output"

let status = function
  | 202 -> Laws.S_kept
  | 400 | 409 -> Laws.S_refused
  | _ -> Laws.S_another

let receipt ~event body =
  match Json.of_string body with
  | Ok (`Assoc said) ->
    (match Signal.text_in said "state", Signal.text_in said "event_id" with
     | Some ("retained" | "already_retained"), Some name ->
       if String.equal name event then Laws.T_own else if String.equal name "" then Laws.T_none else Laws.T_other
     | (Some _ | None), (Some _ | None) -> Laws.T_none)
  | Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | Error _ -> Laws.T_none

let ask clock t ~output ~tried ~key ({ body; event } : Letter.t) =
  let signature = Digestif.SHA256.(to_hex (hmac_string ~key body)) in
  match
    Masc_http_client.request ~clock ~timeout_sec:(patience ~tried) ~max_body_bytes:most ~method_:`POST
      ~url:(Printf.sprintf "http://127.0.0.1:%d/api/v1/lane-webhooks/%s/%s" t.port t.installation output)
      ~headers:[ "Content-Type", "application/json"; "X-MASC-Signature", "sha256=" ^ signature ] ~body ()
  with
  | Ok reply ->
    Laws.A_said (status reply.status, receipt ~event reply.body), Printf.sprintf "MASC answered %d" reply.status
  | Error failure ->
    let answer = match Masc_http_client.reach_of_failure failure with
      | Masc_http_client.Not_sent -> Laws.A_no_line
      | Masc_http_client.Maybe_sent -> Laws.A_nothing in
    answer, Masc_http_client.failure_to_string failure

let post clock t (kept : Signal.kept) letter =
  let output = Signal.line kept in
  match key t ~output with
  | Error reason -> Laws.A_no_line, reason
  | Ok key -> ask clock t ~output ~tried:(kept.signal.sg_attempts > 0) ~key letter

(* -- What becomes of the signal. -- *)

let refused = "rejected_or_unconfigured"
let expired = "preparation_expired"

(* When it is of no use any more. *)
let useless_from (kept : Signal.kept) =
  if kept.signal.sg_call.cl_kind <> Kinds.Shift_prepare then None
  else
    match List.assoc_opt "slot_start" kept.payload with
    | Some (`Int start) -> Some (Float.of_int start)
    | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None -> None

let give_up db (kept : Signal.kept) ~at =
  let* () = Signals.failed db kept.id (Signals.Refused expired) ~at in
  Ok Too_late

type start = Goes | Ends of ended

let start db (kept : Signal.kept) ~until ~now =
  Database.transaction db (fun db ->
    let* on_air = Radio_store.Mode.on_air (Database.reading db) in
    let* known = Signal.find (Database.reading db) kept.id in
    let waits = Option.fold known ~none:false ~some:(fun (known : Signal.kept) -> Kinds.waits known.signal) in
    if (not waits) || (Kinds.live_only kept.signal.sg_call.cl_kind && not on_air) then Ok (Ends Not_now)
    else
      match until with
      | Some instant when instant <= now -> Result.map (fun ended -> Ends ended) (give_up db kept ~at:now)
      | Some _ | None ->
        let* claimed = Signals.claim db kept in
        Ok (if claimed then Goes else Ends Not_now))

let record db (kept : Signal.kept) ~event ~reconnected ~at outcome =
  Database.transaction db (fun db ->
    let failed failure = Result.map (fun () -> false) (Signals.failed db kept.id failure ~at) in
    match outcome with
    | Laws.O_arrived -> Signals.delivered db kept.id ~receipt:event ~at
    | Laws.O_refused -> failed (Signals.Refused refused)
    | Laws.O_taken_for_another | Laws.O_unknown | Laws.O_never_left ->
      let free = Laws.unsent_yet kept.signal.sg_unsent outcome in
      let never_left = if free then Some kept.signal.sg_attempts else None in
      failed (Signals.Lost { reconnected; never_left }))

let within clock ~until ~now act =
  match until with
  | None -> Some (act ())
  | Some instant ->
    match Eio.Time.with_timeout clock (instant -. now) (fun () -> Ok (act ())) with
    | Ok answer -> Some answer
    | Error `Timeout -> None

let deliver clock db t ~now ~connections (kept : Signal.kept) =
  let* letter = Letter.write ~installation:t.installation kept in
  let until = useless_from kept in
  let began = now () in
  let* start = start db kept ~until ~now:began in
  match start with
  | Ends ended -> Ok ended
  | Goes ->
    let before = connections () in
    match within clock ~until ~now:began (fun () -> post clock t kept letter) with
    | None -> Database.transaction db (fun db -> give_up db kept ~at:(now ()))
    | Some (answer, trouble) ->
      let outcome = Laws.learned answer in
      let reconnected = connections () <> before in
      let* counts = record db kept ~event:letter.event ~reconnected ~at:(now ()) outcome in
      Ok (Called { outcome; counts; trouble = (if outcome = Laws.O_arrived then None else Some trouble) })
