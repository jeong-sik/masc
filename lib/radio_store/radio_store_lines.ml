module Config = Radio_station.Config
module Lines = Map.Make (String)
module Presenters = Radio_store_presenters
module Text = Radio_station.Text

open Result.Syntax

let returns (station : Config.t) ~outputs =
  let wired output = List.mem output outputs in
  let connect role who =
    let* send = Text.port role who in
    let+ back = Text.port "return" who in
    let found = List.find_opt (String.equal back) outputs in
    if Radio_shifts_laws.private_line (wired send) (Option.is_some found) found back then Some (send, back)
    else None in
  let named role names = Masc_result_list.map (connect role) (List.sort_uniq String.compare names) in
  let* hosts = named "mic" (Presenters.roster station @ station.standby_hosts) in
  let* guests = named "panel" (Presenters.guests station) in
  let add stored (send, back) =
    let* lines = stored in
    match Lines.find_opt send lines with
    | Some prior when not (String.equal prior back) -> Error ("ambiguous radio return line for " ^ send)
    | Some _ | None -> Ok (Lines.add send back lines) in
  let+ lines = List.fold_left add (Ok Lines.empty) (List.filter_map Fun.id (hosts @ guests)) in
  fun send -> Lines.find_opt send lines
