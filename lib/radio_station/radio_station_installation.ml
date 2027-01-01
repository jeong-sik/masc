open Result.Syntax

module Table = Radio_station_table
module Text = Radio_station_text
module Wiring = Radio_station_wiring
module Names = Set.Make (String)

let record ~installation ~(roster : Wiring.roster) ~steer =
  let quote = Otoml_strings.quote in
  let handles names = "[" ^ String.concat ", " (List.map quote (Wiring.distinct names)) ^ "]" in
  Printf.sprintf
    "installation = %s\nname = %s\nmotto = %s\nsteer = %b\nhosts = %s\n\
     standby_hosts = %s\npanelists = %s\nnewsroom = %s\n"
    (quote installation) (quote roster.name) (quote roster.motto) steer
    (handles roster.hosts) (handles roster.standby_hosts) (handles roster.panelists) (handles roster.newsroom)

let read ~installation text =
  let* parsed = Otoml_strings.parse text in
  let* doc = Table.table "radio-ports.toml" parsed in
  let fields = [ "installation"; "name"; "motto"; "steer"; "hosts"; "standby_hosts"; "panelists"; "newsroom" ] in
  let* () = Table.only fields doc in
  let* () = match List.find_opt (fun field -> Option.is_none (Table.find doc field)) fields with
    | None -> Ok ()
    | Some name -> Table.error "radio-ports.toml has no %s" name in
  let* original = Table.required Text.slug doc "installation" in
  if not (String.equal installation original) then Error "The radio ports belong to another installation"
  else
    let* name = Table.required (Text.plain ~most:80) doc "name" in
    let* motto = Table.filled_or "" (Text.plain ~most:180) doc "motto" in
    let* steer = Table.flag doc "steer" in
    let* hosts = Table.texts Text.handle doc "hosts" in
    let* standby_hosts = Table.texts Text.handle doc "standby_hosts" in
    let* panelists = Table.texts Text.handle doc "panelists" in
    let+ newsroom = Table.texts Text.handle doc "newsroom" in
    { Wiring.name; motto; hosts; standby_hosts; panelists; newsroom }, steer

let complete_replacement ~before ~after =
  let people (r : Wiring.roster) = Names.of_list (r.hosts @ r.standby_hosts @ r.panelists) in
  let current = people after in
  not (Names.is_empty current) && Names.disjoint (people before) current
