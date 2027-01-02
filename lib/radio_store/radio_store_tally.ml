module Audience = Radio_store_audience
module Config = Radio_station.Config
module Database = Radio_store_database

open Result.Syntax

type t = {
  db : Database.t;
  config : unit -> Config.t;
  now : unit -> float;
  audience : Audience.t Atomic.t;
  sampling : bool Atomic.t;
}

let create db ~config ~now =
  { db; config; now; audience = Atomic.make Audience.nobody; sampling = Atomic.make false }

let current t = Atomic.get t.audience

let discard t = Database.serialized t.db (fun () -> Atomic.set t.audience Audience.nobody)

let interrupt_sampling t =
  Database.serialized t.db (fun () -> Atomic.set t.audience (Audience.interrupt_sampling (current t)))

type outcome = Off | Bad_report of string | Full | Recorded

(* Read the settings again after the request body and any prior
   transaction. Never let a sample replace a newer report, or expose
   a report to the operator before its listening time is committed. *)
let report t ~channel body =
  Database.serialized t.db @@ fun () ->
  let config = t.config () in
  match config.listener_counts with
  | None ->
    Atomic.set t.audience Audience.nobody;
    Ok Off
  | Some limits ->
    match Audience.read_report ~channel:(channel config) body with
    | Error why -> Ok (Bad_report why)
    | Ok report ->
      let+ result = Audience.report t.db ~limits ~now:(t.now ()) (current t) report in
      match result with
      | Audience.Full -> Full
      | Audience.Counted listeners ->
        Atomic.set t.audience listeners;
        Recorded

let sample t =
  Database.serialized t.db @@ fun () ->
  let config = t.config () in
  let enabled (ch : Config.channel) = if ch.air.ch_enabled then Some ch.id else None in
  let channels = List.filter_map enabled config.channels in
  let limits = config.listener_counts in
  let+ listeners = Audience.sample t.db ~limits ~channels ~now:(t.now ()) (current t) in
  Atomic.set t.audience listeners;
  match limits with
  | None -> Config.min_listener_period
  | Some limits -> limits.period

let run t ~mono ~warn =
  let rec loop () =
    let seconds = match sample t with
      | Ok seconds -> seconds
      | Error why -> warn why; Config.min_listener_period in
    Eio.Time.Mono.sleep mono (float_of_int seconds);
    loop () in
  if Atomic.compare_and_set t.sampling false true then
    Fun.protect ~finally:(fun () -> Atomic.set t.sampling false) loop
  else Error "Already sampling the station audience"
