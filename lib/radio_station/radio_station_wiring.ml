module Index = Map.Make (String)
module Lines = Toml_line_editor
module Names = Set.Make (String)
module Publication = Radio_station_publication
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
  installation : string;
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

let offered policy ~outputs =
  { policy with shared_outputs = List.filter (fun name -> List.mem name outputs) (shared policy) }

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
  let t = { installation; title; description; policy; guests = Names.of_list roster.panelists;
            lines; reviews; requests } in
  (* Two different handles may produce the same port, including a literal
     handle that happens to equal another handle's folded spelling. *)
  let* () = match Addon_records.Json.repeated (bindings t) with
    | Some id -> Table.error "Conflicting recipients or delivery roles for output %s" id
    | None -> Ok () in
  match Addon_records.Json.repeated (List.map (fun c -> c.id) (cables t)) with
  | Some id -> Table.error "Conflicting recipients for cable %s" id
  | None -> Ok t

let previous ~policy ~installation ~current ~candidates ~private_outputs =
  let names = distinct (current.hosts @ current.standby_hosts @ current.panelists @ current.newsroom @ candidates) in
  let owners role =
    let* pairs = Masc_result_list.map (fun name ->
      let+ id = Text.port (prefix role) name in id, name) names in
    let collect output =
      match List.filter_map (fun (id, name) -> if String.equal output id then Some name else None) pairs with
      | [] -> Ok None
      | [ name ] -> Ok (Some name)
      | _ -> Table.error "Ambiguous owner of the published output %s" output in
    let+ owners = Masc_result_list.map collect private_outputs in
    List.filter_map Fun.id owners in
  let* hosts = owners Microphone in
  let* panelists = owners Panel in
  let* newsroom = owners Desk in
  (* A legacy microphone does not distinguish hosts from substitutes.
     Treat its listener route as pre-existing so a deliberate omission
     cannot cause an automatic reconnection. *)
  let roster = { current with hosts; standby_hosts = []; panelists; newsroom } in
  let make steer = plan ~policy ~installation ~roster ~review_to:[] ~steer in
  let matches plan = List.equal String.equal private_outputs (List.map (fun line -> line.cable.id) plan.lines) in
  let* plain = make false in
  if matches plain then Ok (roster, plain, false)
  else
    let* steered = make true in
    if matches steered then Ok (roster, steered, true)
    else Error "The published outputs cannot establish the previous roster. Publish the station once by hand."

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

(* The complete table we publish is also the one an upgrade may remove. *)
let cable_fields ~text ~flag cable =
  [ "id", text cable.id; "from", text cable.source; "to", text cable.target;
    "wake", text cable.wake; "when", text "any"; "exclude_actor", flag false ]

let cable_text cable =
  let field (key, value) = key ^ " = " ^ value ^ "\n" in
  "\n[[cables]]\n" ^ render field (cable_fields ~text:quote ~flag:string_of_bool cable)

let cable_table cable =
  let text value = Otoml.TomlString value and flag value = Otoml.TomlBoolean value in
  Otoml.TomlTable (cable_fields ~text ~flag cable)

let patch t =
  Printf.sprintf "[patch]\nname = %s\ndescription = %s\nenabled = true\noperator_authority = true\n%s"
    (quote t.title) (quote t.description) (render cable_text (cables t))

(* Keep all the original tables for comparison, including the fields that
   never occur on a generated cable. One output can have several readers. *)
type routes = {
  by_id : (string * string) Index.t;
  by_source : string list Index.t;
  rows : (string * Otoml.t) list;
}

let targets routes source =
  match Index.find_opt source routes.by_source with Some names -> names | None -> []

(* Patchbay requires an array of tables. Appending a table to an inline
   assignment such as [cables = []] would redefine a TOML key. *)
let installed_cables root =
  match Table.find root "cables" with
  | None -> Ok []
  | Some (Otoml.TomlTableArray entries) -> Ok entries
  | Some Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _
                | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _ | TomlArray _ | TomlTable _
                | TomlInlineTable _) -> Error "The installed patch needs [[cables]] tables"

let installed_routes root =
  let* entries = installed_cables root in
  let rec read routes = function
    | [] -> Ok { routes with rows = List.rev routes.rows }
    | value :: rest ->
      let* entry = checked_table "[[cables]]" value in
      let* id = Table.required Result.ok entry "id" in
      let* source = Table.required Result.ok entry "from" in
      let* target = Table.required Result.ok entry "to" in
      if Index.mem id routes.by_id then Table.error "Patch has duplicate cable id %s" id
      else
        read { by_id = Index.add id (source, target) routes.by_id;
               by_source = Index.add source (target :: targets routes source) routes.by_source;
               rows = (id, value) :: routes.rows } rest in
  read { by_id = Index.empty; by_source = Index.empty; rows = [] } entries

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

let conflict cable = Table.error "Patch already uses %s for a different output. Check its routing." cable.id

let addition routes request line =
  let cable = line.cable in
  match request, targets routes cable.source with
  | Missing_returns, _ :: _ -> Ok None
  | Connect _, _ :: _ :: _ ->
    Table.error "Patch has multiple cables from %s. Connect this guest only once." cable.source
  | Connect _, [ target ] ->
    if not (String.equal target cable.target) then
      Table.error "Patch connects %s to %s instead of %s" cable.source target cable.target
    else
      (match Index.find_opt cable.id routes.by_id with
       | Some (source, _) when not (String.equal source cable.source) -> conflict cable
       | None | Some _ -> Ok None)
  | (Missing_returns | Connect _), [] ->
    if Index.mem cable.id routes.by_id then conflict cable else Ok (Some cable)

let extend t ~installed ~connect_guests =
  let* request = selection t connect_guests in
  match List.filter (selected request) t.lines with
  | [] -> Ok installed
  | wanted ->
    let* root = document "installed patch" installed in
    let* routes = installed_routes root in
    let+ additions = Masc_result_list.map (addition routes request) wanted in
    installed ^ render cable_text (List.filter_map Fun.id additions)

(* Only the roster owns these cables. A review route always belongs to
   the operator, even when the original installation drew it for them. *)
type use = Private of role | Listener_requests

let roster_cables plan =
  List.map (fun line -> Private line.role, line.cable) plan.lines @
  List.map (fun cable -> Listener_requests, cable) plan.requests

(* A change of wake policy does not rewire a continuing role. An id that
   now describes a different person is a collision across the two plans. *)
let changes before after =
  let remember index ((_, cable) as entry) = Index.add cable.id entry index in
  let rec compare gone fresh = function
    | [] -> Ok (gone, List.rev fresh)
    | ((use, cable) as entry) :: rest ->
      match Index.find_opt cable.id gone with
      | None -> compare gone (entry :: fresh) rest
      | Some (previous, old) ->
        if previous = use && String.equal old.source cable.source && String.equal old.target cable.target
        then compare (Index.remove cable.id gone) fresh rest
        else Table.error "Cable %s has different assignments in the two station plans" cable.id in
  compare (List.fold_left remember Index.empty before) [] after

let check_destinations routes managed =
  let sources = Names.of_list (List.map (fun (_, cable) -> cable.source) managed) in
  Masc_result_list.iter (fun source ->
    match Addon_records.Json.repeated (targets routes source) with
    | None -> Ok ()
    | Some target -> Table.error "Patch has duplicate connections from %s to %s" source target)
    (Names.elements sources)

let new_connection routes (use, cable) =
  (* A private output keeps any route the operator already gave it.
     Listener requests share one output across all presenters. *)
  let takes target = match use with
    | Private _ -> true
    | Listener_requests -> String.equal target cable.target in
  match Index.find_opt cable.id routes.by_id with
  | Some (source, target) when not (String.equal source cable.source && takes target) ->
    Table.error "Patch already uses %s for a different route" cable.id
  | Some _ | None ->
    if List.exists takes (targets routes cable.source) then Ok None else Ok (Some cable)

let rec remove_cables text = function
  | [] -> Ok text
  | (id, _) :: rest ->
    let* text = Lines.remove_table_array_entry text ~path:"cables" ~id_key:"id" ~id
                |> Result.map_error Lines.refusal_message in
    remove_cables text rest

let check_edit (root : Table.table) kept additions text =
  let entries = List.map snd kept @ List.map cable_table additions in
  let fields = List.remove_assoc "cables" root.fields in
  let expected = match entries with
    | [] -> fields
    | _ :: _ -> ("cables", Otoml.TomlTableArray entries) :: fields in
  let* actual = document "updated patch" text in
  if Publication.same (Otoml.TomlTable expected) (Otoml.TomlTable actual.fields)
  then Ok text
  else Error "The patch edit would change more than the planned radio cables"

let follow ~before ~after ~installed =
  if not (String.equal before.installation after.installation)
  then Error "The two radio plans belong to different installations"
  else
    let before = roster_cables before and after = roster_cables after in
    let* gone, fresh = changes before after in
    let* root = document "installed patch" installed in
    let* routes = installed_routes root in
    let* () = check_destinations routes (before @ after) in
    let removable (id, value) =
      match Index.find_opt id gone with
      | Some (_, cable) -> Publication.same value (cable_table cable)
      | None -> false in
    let removed, kept = List.partition removable routes.rows in
    let* additions = Masc_result_list.map (new_connection routes) fresh in
    let additions = List.filter_map Fun.id additions in
    let* remainder = remove_cables installed removed in
    if Lines.comment_count remainder <> Lines.comment_count installed
    then Error "Removing a radio cable would lose a comment. Move its notes above the cable first."
    else check_edit root kept additions (remainder ^ render cable_text additions)
