(* Plan from the same station document that a publication will bind. The
   publisher alone holds the filesystem lock. An upgrade can change only
   the package. A named connection belongs to an explicit manual edit. *)
open Result.Syntax

module Config = Radio_station.Config
module FC = Patchbay_first_class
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
    | Upgrade -> "declaration" :: package in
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
    Ok (doc, action, installation, policy, roster, channels)

let additions installation original (parsed : Patch.patch_doc) =
  let* existing = match original with
    | None -> Ok []
    | Some old ->
      let+ patch = Result.map_error Patch.parse_error_to_string (Patch.parse_toml ~id:installation old) in
      List.map (fun (c : Patchbay_signal.cable) -> c.id) patch.cables in
  let cable (c : Patchbay_signal.cable) =
    if List.mem c.id existing then None
    else Some (`Assoc [
      "id", `String c.id; "from", `String (FC.out_jack_to_string c.from_jack);
      "to", `String (FC.in_jack_to_string c.to_jack); "wake", `String (FC.wake_mode_to_string c.wake)
    ]) in
  Ok (`List (List.filter_map cable parsed.cables))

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
  let* parsed = Result.map_error Patch.parse_error_to_string (Patch.parse_toml ~id:installation result) in
  let* () =
    if not (List.is_empty connect_guests) && (not parsed.enabled || not (Patch.has_operator_authority parsed))
    then Error "Connecting a guest requires an enabled operator patch"
    else Ok () in
  let+ added = additions installation patch parsed in
  plan, [ "patch", `String result; "added_cables", added ]

let upgrade doc ~installation ~policy ~roster =
  let* declaration = Table.required text doc "declaration" in
  let plan ~steer = Wiring.plan ~policy ~installation ~roster ~review_to:[] ~steer in
  let* plain = plan ~steer:false in
  let* steered = plan ~steer:true in
  let+ use_returns = Publication.upgrade ~declaration
      ~plain:(Wiring.webhooks plain) ~steered:(Wiring.webhooks steered) in
  (if use_returns then steered else plain), [ "added_cables", `List [] ]

let answer input =
  let* doc, action, installation, policy, roster, channels = request input in
  let* plan, edits = match action with
    | Upgrade -> upgrade doc ~installation ~policy ~roster
    | Wiring | Publish -> manual doc ~installation ~policy ~roster in
  let outputs = Wiring.outputs plan in
  let+ changes = match action with
    | Wiring -> Ok (("outputs", `String outputs) :: edits)
    | Publish | Upgrade ->
      let* source = Table.required text doc "source" in
      let* command = Table.texts text doc "command" in
      let+ manifest = Publication.manifest ~source ~installation ~command ~shared:(Wiring.shared policy) ~outputs in
      ("manifest", `String manifest) :: edits in
  `Assoc (("channels", strings channels) :: ("bindings", strings (Wiring.bindings plan)) ::
          ("webhooks", `String (Wiring.webhooks plan)) :: changes)

let main () =
  match answer (In_channel.input_all stdin) with
  | Ok plan -> print_endline (Yojson.Safe.to_string plan); 0
  | Error reason -> prerr_endline reason; 2
