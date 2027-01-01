module Index = Map.Make (String)
module Names = Set.Make (String)
module Table = Radio_station_table
module Text = Radio_station_text

open Result.Syntax

type roster = {
  name : string;
  motto : string;
  hosts : string list;
  standby_hosts : string list;
  panelists : string list;
  newsroom : string list;
}

type role = Microphone | Script | Panel | Desk | Return
type policy = {
  shared_outputs : string list;
  mic : string;
  script : string;
  panel : string;
  desk : string;
  back : string;
  listener_request : string;
  script_review : string;
}

type cable = { id : string; source : string; target : string; wake : string }
type line = { role : role; keeper : string; cable : cable }

type t = {
  title : string;
  description : string;
  policy : policy;
  guests : Names.t;
  lines : line list;
  reviews : cable list;
  requests : cable list;
}

let checked_table place value =
  let* table = Table.table place value in
  match Addon_records.Json.repeated (List.map fst table.fields) with
  | Some key -> Table.error "Duplicate %s key in %s" key place
  | None -> Ok table

let document place text =
  if not (String.is_valid_utf_8 text) then Table.error "%s is not UTF-8 text" place
  else
    let* text = Otoml_strings.normalize_editor_source text in
    match Otoml.Parser.from_string_result text with
    | Ok value -> checked_table place value
    | Error reason -> Error reason
    | exception (Otoml.Duplicate_key reason | Otoml.Parse_error (_, reason)) -> Error reason

let section root name keys =
  match Table.find root name with
  | None -> Table.error "Missing [%s] in patchbay.toml" name
  | Some value ->
    let* table = checked_table name value in
    let+ () = Table.only keys table in
    table

let request_output = "requests"
let review_output = "script_review"

let prefix = function
  | Microphone -> "mic"
  | Script -> "script"
  | Panel -> "panel"
  | Desk -> "desk"
  | Return -> "return"

let output_id name =
  if Result.is_ok (Text.handle name) && String.for_all Text.key_character name &&
     String.equal name (String.lowercase_ascii name)
  then Ok name
  else Error "must contain valid lowercase radio output names"

let policy ~wake text =
  let* root = document "patchbay.toml" text in
  let* () = Table.only [ "shared"; "wake" ] root in
  let* common = section root "shared" [ "webhooks" ] in
  let* shared_outputs = Table.texts output_id common "webhooks" in
  let* () = match Addon_records.Json.repeated shared_outputs with
    | Some id -> Table.error "Duplicate shared webhook %s" id
    | None -> Ok () in
  let required = [ request_output; review_output ] in
  let* () = Masc_result_list.iter (fun id ->
    if List.mem id shared_outputs then Ok ()
    else Table.error "shared.webhooks must include %s" id) required in
  let roles = List.map prefix [ Microphone; Script; Panel; Desk; Return ] in
  let* modes = section root "wake" (roles @ required) in
  let read name = Table.required wake modes name in
  let* mic = read (prefix Microphone) in
  let* script = read (prefix Script) in
  let* panel = read (prefix Panel) in
  let* desk = read (prefix Desk) in
  let* back = read (prefix Return) in
  let* listener_request = read request_output in
  let+ script_review = read review_output in
  { shared_outputs; mic; script; panel; desk; back; listener_request; script_review }

let shared policy = policy.shared_outputs

let distinct names =
  let rec collect seen acc = function
    | [] -> List.rev acc
    | name :: rest when Names.mem name seen -> collect seen acc rest
    | name :: rest -> collect (Names.add name seen) (name :: acc) rest in
  collect Names.empty [] names

let inbox keeper = "keeper:" ^ keeper ^ ".in.inbox"
let source installation output = Printf.sprintf "addon:%s/%s.out.%s" installation installation output

let private_line policy installation (role, keeper) =
  let wake = match role with
    | Microphone -> policy.mic
    | Script -> policy.script
    | Panel -> policy.panel
    | Desk -> policy.desk
    | Return -> policy.back in
  let+ id = Text.port (prefix role) keeper in
  let cable = { id; source = source installation id; target = inbox keeper; wake } in
  { role; keeper; cable }

let cables t = t.reviews @ List.map (fun line -> line.cable) t.lines @ t.requests
let bindings t = shared t.policy @ List.map (fun line -> line.cable.id) t.lines

let plan ~policy ~installation ~roster ~review_to ~steer =
  let* installation = Text.slug installation in
  let* title = Text.plain ~most:80 roster.name in
  let* description =
    if String.equal roster.motto "" then Ok "Multi-channel radio broadcast patch"
    else Text.plain ~most:180 roster.motto in
  let* targets = Masc_result_list.map (Text.plain ~most:240) review_to in
  let review index target =
    { id = Printf.sprintf "review-route-%d" (index + 1);
      source = source installation review_output; target; wake = policy.script_review } in
  let reviews = List.mapi review (distinct targets) in
  let presenters = roster.hosts @ roster.standby_hosts in
  let give role names = List.map (fun name -> role, name) (distinct names) in
  let assignments =
    give Microphone presenters @ give Script (presenters @ roster.newsroom) @
    give Panel roster.panelists @ give Desk roster.newsroom @
    (if steer then give Return (presenters @ roster.panelists) else []) in
  let* lines = Masc_result_list.map (private_line policy installation) assignments in
  let request keeper =
    let+ id = Text.port request_output keeper in
    { id; source = source installation request_output; target = inbox keeper; wake = policy.listener_request } in
  let* requests = Masc_result_list.map request (distinct roster.hosts) in
  let t = { title; description; policy; guests = Names.of_list roster.panelists; lines; reviews; requests } in
  (* Two different handles may produce the same port, including a literal
     handle that happens to equal another handle's folded spelling. *)
  let* () = match Addon_records.Json.repeated (bindings t) with
    | Some id -> Table.error "Conflicting recipients or delivery roles for output %s" id
    | None -> Ok () in
  match Addon_records.Json.repeated (List.map (fun c -> c.id) (cables t)) with
  | Some id -> Table.error "Conflicting recipients for cable %s" id
  | None -> Ok t

let quote = Otoml_strings.quote
let render f values = String.concat "" (List.map f values)

let outputs t =
  let output line =
    let id = line.cable.id in
    Printf.sprintf "\n[world.outputs.%s]\nlanes = [%s]\n" id (quote ("radio/" ^ id)) in
  render output t.lines

let webhooks t =
  let hook id guest =
    let fork = match guest with
      | None -> ""
      | Some name -> Printf.sprintf "fork = { kind = \"radio_panel\", guest = %s }\n" (quote name) in
    Printf.sprintf
      "\n[[webhooks]]\nid = %s\ndirection = \"inbound\"\nprotocol = \"masc_v1\"\n\
       identity = { kind = \"installation\" }\noutput_id = %s\nsecret_name = \"signing\"\n%s"
      (quote id) (quote id) fork in
  let private_hook line =
    let guest = match line.role with
      | Panel -> Some line.keeper
      | Return when Names.mem line.keeper t.guests -> Some line.keeper
      | Microphone | Script | Desk | Return -> None in
    hook line.cable.id guest in
  render (fun id -> hook id None) (shared t.policy) ^ render private_hook t.lines

let cable_text cable =
  Printf.sprintf
    "\n[[cables]]\nid = %s\nfrom = %s\nto = %s\nwake = %s\nwhen = \"any\"\nexclude_actor = false\n"
    (quote cable.id) (quote cable.source) (quote cable.target) (quote cable.wake)

let patch t =
  Printf.sprintf "[patch]\nname = %s\ndescription = %s\nenabled = true\noperator_authority = true\n%s"
    (quote t.title) (quote t.description) (render cable_text (cables t))

(* Index only the installed connections. The operator owns their spelling,
   order and wake policy, including any hand-written return routes. *)
type destination = One of string | Multiple
type routes = { by_id : string Index.t; by_source : destination Index.t }

(* Patchbay requires an array of tables. Appending a table to an inline
   assignment such as [cables = []] would redefine a TOML key. *)
let installed_cables root =
  match Table.find root "cables" with
  | None -> Ok []
  | Some (Otoml.TomlTableArray entries) -> Ok entries
  | Some Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _
                | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _ | TomlArray _ | TomlTable _
                | TomlInlineTable _) -> Error "The installed patch needs [[cables]] tables"

let installed_routes text =
  let* root = document "installed patch" text in
  let* entries = installed_cables root in
  let rec read routes = function
    | [] -> Ok routes
    | value :: rest ->
      let* entry = checked_table "[[cables]]" value in
      let* id = Table.required Result.ok entry "id" in
      let* source = Table.required Result.ok entry "from" in
      let* target = Table.required Result.ok entry "to" in
      if Index.mem id routes.by_id then Table.error "Patch has duplicate cable id %s" id
      else
        let destination = if Index.mem source routes.by_source then Multiple else One target in
        read { by_id = Index.add id source routes.by_id;
               by_source = Index.add source destination routes.by_source } rest in
  read { by_id = Index.empty; by_source = Index.empty } entries

type request = Missing_returns | Connect of Names.t

let selection t = function
  | [] -> Ok Missing_returns
  | guests ->
    let guest name =
      let* name = Text.handle name in
      if Names.mem name t.guests then Ok ()
      else Table.error "%s is not a panelist on this station" name in
    let+ () = Masc_result_list.iter guest guests in
    Connect (Names.of_list guests)

let selected request line =
  match line.role, request with
  | Return, Missing_returns -> true
  | (Panel | Return), Connect names -> Names.mem line.keeper names
  | Panel, Missing_returns | (Microphone | Script | Desk), (Missing_returns | Connect _) -> false

let guest_bindings t names =
  let request = Connect (Names.of_list names) in
  List.filter_map (fun line ->
    if selected request line && Names.mem line.keeper t.guests then Some line.cable.id else None) t.lines

let addition routes request line =
  let cable = line.cable in
  let conflict () = Table.error "Patch already uses %s for a different output. Check its routing." cable.id in
  match request, Index.find_opt cable.source routes.by_source with
  | Missing_returns, Some (One _ | Multiple) -> Ok None
  | Connect _, Some Multiple ->
    Table.error "Patch has multiple cables from %s. Connect this guest only once." cable.source
  | Connect _, Some (One target) ->
    if not (String.equal target cable.target) then
      Table.error "Patch connects %s to %s instead of %s" cable.source target cable.target
    else
      (match Index.find_opt cable.id routes.by_id with
       | Some source when not (String.equal source cable.source) -> conflict ()
       | None | Some _ -> Ok None)
  | (Missing_returns | Connect _), None ->
    if Index.mem cable.id routes.by_id then conflict () else Ok (Some cable)

let extend t ~installed ~connect_guests =
  let* request = selection t connect_guests in
  match List.filter (selected request) t.lines with
  | [] -> Ok installed
  | wanted ->
    let* routes = installed_routes installed in
    let+ additions = Masc_result_list.map (addition routes request) wanted in
    installed ^ render cable_text (List.filter_map Fun.id additions)
