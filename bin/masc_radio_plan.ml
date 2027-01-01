(* A private, read-only request. The publisher supplies the station,
   the package's policy and any previous installation. No network or DB. *)
open Result.Syntax

module Config = Radio_station.Config
module FC = Patchbay_first_class
module Installation = Radio_station.Installation
module Patch = Patchbay_toml
module Presenters = Radio_store.Presenters
module Publication = Radio_station.Publication
module Table = Radio_station.Table
module Text = Radio_station.Text
module Wiring = Radio_station.Wiring

type action = Wiring | Publish | Upgrade

let action = function
  | "wiring" -> Ok Wiring
  | "publish" -> Ok Publish
  | "upgrade" -> Ok Upgrade
  | _ -> Error "expected wiring, publish or upgrade"

let text value = Ok value
let strings values = `List (List.map (fun value -> `String value) values)

let wake name =
  match FC.wake_mode_of_string name with
  | None -> Error "expected a Patchbay wake mode"
  | Some mode -> Ok (FC.wake_mode_to_string mode)

let request input =
  let* json = Addon_records.Json.of_string input in
  let* value = Table.of_json json in
  let* doc = Table.table "radio plan" value in
  let* action = Table.required action doc "action" in
  let manual = [ "steer"; "review_to"; "patch"; "connect_guests"; "declaration" ] in
  let package = [ "source"; "command"; "local_channel" ] in
  let fields = match action with
    | Wiring -> manual
    | Publish -> package @ manual
    | Upgrade -> [ "declaration"; "patch"; "previous_ports"; "previous_policy"; "published_outputs" ] @ package in
  let* () = Table.only ("action" :: "installation" :: "station" :: "policy" :: fields) doc in
  let* policy = Table.required (Wiring.policy ~wake) doc "policy" in
  let* () = match List.find_opt (fun name -> Option.is_none (FC.addon_output_port name)) (Wiring.shared policy) with
    | Some name -> Error ("Invalid shared output: " ^ name)
    | None -> Ok () in
  let* installation = Table.required Text.slug doc "installation" in
  let* station = Table.required Config.of_toml doc "station" in
  let channels = List.map (fun (c : Config.channel) -> c.id) station.channels in
  let* local = Table.given Text.slug doc "local_channel" in
  match local with
  | Some channel when not (List.mem channel channels) -> Error ("Unknown channel: " ^ channel)
  | Some _ | None ->
    let roster : Wiring.roster = {
      name = station.name; motto = station.motto;
      hosts = Presenters.roster station; standby_hosts = station.standby_hosts;
      panelists = Presenters.guests station; newsroom = station.newsroom;
    } in
    (* The operator can omit the station patch entirely. Even then the
       declaration must not grant a fork to an invalid Keeper name. *)
    let* () = Masc_result_list.iter (fun name ->
      let+ _ = FC.validate_keeper_name name in ())
        (roster.hosts @ roster.standby_hosts @ roster.panelists @ roster.newsroom) in
    Ok (doc, action, installation, policy, roster, channels)

let parse_patch id text =
  Result.map_error Patch.parse_error_to_string (Patch.parse_toml ~id text)

let cable_info (c : Patchbay_signal.cable) =
  `Assoc [
    "id", `String c.id; "from", `String (FC.out_jack_to_string c.from_jack);
    "to", `String (FC.in_jack_to_string c.to_jack); "wake", `String (FC.wake_mode_to_string c.wake)
  ]

let patch_changes installation original result =
  let* existing = match original with
    | None -> Ok []
    | Some old ->
      let+ patch = parse_patch installation old in
      patch.cables in
  let* actual = match result with
    | None -> Ok []
    | Some text ->
      let+ patch = parse_patch installation text in
      patch.cables in
  let difference before after =
    let ids = List.map (fun (c : Patchbay_signal.cable) -> c.id) before in
    let missing (c : Patchbay_signal.cable) = not (List.mem c.id ids) in
    `List (List.map cable_info (List.filter missing after)) in
  let patch = match result with None -> `Null | Some text -> `String text in
  Ok [ "patch", patch; "added_cables", difference existing actual; "removed_cables", difference actual existing ]

let manual doc ~installation ~policy ~roster =
  let* steer = Table.flag doc "steer" in
  let* review_to = Table.texts (Text.plain ~most:240) doc "review_to" in
  let* connect_guests = Table.texts Text.handle doc "connect_guests" in
  let* patch = Table.given text doc "patch" in
  let* plan = Wiring.plan ~policy ~installation ~roster ~review_to ~steer in
  let* () = match connect_guests with
    | [] -> Ok ()
    | _ :: _ ->
      let* declaration = Table.required text doc "declaration" in
      let permitted = Wiring.guest_bindings plan connect_guests in
      Publication.guest_additions ~declaration ~planned:(Wiring.webhooks plan) ~permitted in
  let* result = match patch, connect_guests with
    | None, [] -> Ok (Wiring.patch plan)
    | None, _ :: _ -> Error "Connecting individual guests requires the existing station patch"
    | Some installed, _ -> Wiring.extend plan ~installed ~connect_guests in
  let* () = match connect_guests with
    | [] -> Ok ()
    | _ :: _ ->
      let* parsed = parse_patch installation result in
      if parsed.enabled && Patch.has_operator_authority parsed then Ok ()
      else Error "Connecting a guest requires an enabled operator patch" in
  let+ edits = patch_changes installation patch (Some result) in
  plan, steer, "", edits

(* The first upgrade has no radio-ports.toml. Read explicit names from
   guest grants and the patch, then generate the entire old port sequence.
   A name is usable only if the manifest AND the webhook plan agree. *)
let legacy_candidates ~installation ~declaration ~patch =
  let* root = Otoml_strings.parse declaration in
  let* fields = Table.table "radio declaration" root in
  let* hooks = Table.items fields "webhooks" in
  let guest item =
    let* row = Table.table "webhook" item in
    let* fork = Table.inside row "fork" in
    Table.given Text.handle fork "guest" in
  let* guests = Masc_result_list.map guest hooks in
  let+ destinations = match patch with
    | None -> Ok []
    | Some text ->
      let+ parsed = parse_patch installation text in
      List.filter_map (fun (c : Patchbay_signal.cable) ->
        match c.to_jack.target with
        | FC.Mod_keeper name ->
          if FC.equal_in_port c.to_jack.port FC.In_keeper_inbox && Result.is_ok (Text.handle name)
          then Some name else None
        | FC.(Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _ | Mod_board _
             | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _ | Mod_walk _) -> None) parsed.cables in
  List.filter_map Fun.id guests @ destinations

let require_handoff ~installation ~policy ~roster ~declaration =
  let make steer = Wiring.plan ~policy ~installation ~roster ~review_to:[] ~steer in
  let* plain = make false in
  let* steered = make true in
  let* _ = Publication.upgrade ~declaration
      ~plain:(Wiring.webhooks plain) ~steered:(Wiring.webhooks steered) in
  Error "The on-air roster was replaced. Publish the station once by hand."

let adopt doc ~installation ~roster ~policy ~outputs ~declaration ~patch =
  let* template = Table.required Otoml_strings.parse doc "source" in
  let* root = Table.table "lane.toml" template in
  let* world = Table.inside root "world" in
  let* static = Table.inside world "outputs" in
  let private_outputs = List.filter (fun id -> Option.is_none (Table.find static id)) outputs in
  let prior = Wiring.offered policy ~outputs in
  let* candidates = legacy_candidates ~installation ~declaration ~patch in
  let* previous, before, steer = Wiring.previous ~policy:prior ~installation ~current:roster
      ~candidates ~private_outputs in
  if Installation.complete_replacement ~before:previous ~after:roster then
    require_handoff ~installation ~policy ~roster ~declaration
  else Ok (before, steer)

let upgrade doc ~installation ~policy ~roster =
  let* declaration = Table.required text doc "declaration" in
  let* outputs = Table.texts text doc "published_outputs" in
  let* patch = Table.given text doc "patch" in
  let* receipt = Table.given (Installation.read ~installation) doc "previous_ports" in
  let* old_policy = Table.given (Wiring.policy ~wake) doc "previous_policy" in
  let* before, steer = match receipt, old_policy with
    | None, None -> adopt doc ~installation ~roster ~policy ~outputs ~declaration ~patch
    | None, Some _ | Some _, None -> Error "Incomplete record of the previous radio ports"
    | Some (previous, steer), Some prior ->
      if Installation.complete_replacement ~before:previous ~after:roster then
        require_handoff ~installation ~roster ~policy ~declaration
      else
        let+ before = Wiring.plan ~policy:prior ~installation ~roster:previous ~review_to:[] ~steer in
        before, steer in
  let* after = Wiring.plan ~policy ~installation ~roster ~review_to:[] ~steer in
  let* changes = Publication.follow ~declaration ~previous:(Wiring.webhooks before)
      ~planned:(Wiring.webhooks after) ~steer in
  let* () =
    if List.for_all (fun binding -> List.mem binding outputs) (Wiring.bindings before) then Ok ()
    else Error "The previous radio ports disagree with the installed manifest" in
  let* result = match patch with
    | None -> Ok None
    | Some installed -> Result.map Option.some (Wiring.follow ~before ~after ~installed) in
  let+ edits = patch_changes installation patch result in
  after, steer, changes, edits

let answer input =
  let* doc, action, installation, policy, roster, channels = request input in
  let* plan, steer, changes, edits = match action with
    | Upgrade -> upgrade doc ~installation ~policy ~roster
    | Wiring | Publish -> manual doc ~installation ~policy ~roster in
  let outputs = Wiring.outputs plan in
  let+ payload = match action with
    | Wiring -> Ok (("outputs", `String outputs) :: edits)
    | Publish | Upgrade ->
      let* source = Table.required text doc "source" in
      let* command = Table.texts text doc "command" in
      let+ manifest = Publication.manifest ~source ~installation ~command ~shared:(Wiring.shared policy) ~outputs in
      let ports = Installation.record ~installation ~roster ~steer in
      ("manifest", `String manifest) :: ("ports", `String ports) ::
      ("webhook_changes", `String changes) :: edits in
  `Assoc (("channels", strings channels) :: ("bindings", strings (Wiring.bindings plan)) ::
          ("webhooks", `String (Wiring.webhooks plan)) :: payload)

let main () =
  match answer (In_channel.input_all stdin) with
  | Ok plan -> print_endline (Yojson.Safe.to_string plan); 0
  | Error reason -> prerr_endline reason; 2
