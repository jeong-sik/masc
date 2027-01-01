module Json = Addon_records.Json
module Options = Radio_install_options
module Process = Radio_install_process
module Programs = Radio_install_programs
module Publish = Radio_install_publish
module Retention = Radio_install_retention
module Source = Radio_install_source
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type previous = {
  declaration : string;
  command : string list;
  inputs : (string * Yojson.Safe.t) list;
}

type t = {
  manifest : string;
  webhooks : string;
  patch : string option;
  ports : string;
  channels : string list;
  bindings : string list;
  added_cables : Yojson.Safe.t;
  removed_cables : Yojson.Safe.t;
  webhook_changes : string;
}

let ( / ) = Filename.concat
let strings words = `List (List.map (fun word -> `String word) words)

let read path =
  let* value = Publish.installed_text path in
  Option.to_result ~none:("Missing radio file " ^ path) value

let document name text =
  let* root = Otoml_strings.parse text in
  Table.table name root

let previous ~root ~declaration ~installed ~releases =
  let* manifest = Publish.declared_manifest ~declaration ~installed in
  let package = Filename.dirname manifest in
  let* digest = Option.to_result ~none:(declaration ^ " names no package that this script published.")
      (Retention.release_name_for_path ~target:manifest ~releases) in
  if not (String.equal (Unix.realpath manifest) (Unix.realpath (releases / digest) / "lane.toml"))
  then Error "The installation does not name the published lane.toml"
  else
    let* commit = Source.installed_commit ~package in
    let* included = Source.contains ~root ~descendant:"HEAD" ~commit in
    if not included then Table.error "The installed radio has changes that this checkout lacks (%s)." (String.sub commit 0 11)
    else
      let* text = read manifest in
      let* doc = document "lane.toml" text in
      let* command = Table.texts Result.ok doc "command" in
      let* world = Table.inside doc "world" in
      let* outputs = Table.inside world "outputs" in
      let* ports = Publish.installed_text (package / "radio-ports.toml") in
      let* policy = Publish.installed_text (package / "patchbay.toml") in
      let* actual = Source.digest package in
      if not (String.equal digest actual) then Error "The previous radio package does not match its digest"
      else
        let add name = Option.map (fun value -> name, `String value) in
        let inputs = [ "declaration", `String installed; "published_outputs", strings (List.map fst outputs.fields) ] @
          List.filter_map Fun.id [ add "previous_ports" ports; add "previous_policy" policy ] in
        Ok { declaration = installed; command; inputs }

let invoke ~package ~input args =
  let program = Programs.worker ~package in
  let* status, output, diagnostic = Process.run ~input (program :: "radio-patchbay" :: args) in
  match status with
  | Unix.WEXITED 0 -> Json.of_string output
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
    Error ("Radio plan refused: " ^ String.trim diagnostic)

let exact keys = function
  | `Assoc fields when List.sort String.compare (List.map fst fields) = List.sort String.compare keys ->
    Ok (fun key -> List.assoc key fields)
  | _ -> Error "Unexpected fields in the station companion's reply"

let text = function
  | `String value when String.is_valid_utf_8 value -> Ok value
  | _ -> Error "Expected UTF-8 text in the station companion's reply"

let nonempty json =
  let* value = text json in
  if String.length value = 0 then Error "Empty name in the station companion's reply" else Ok value

let entries read = function
  | `List values -> Masc_result_list.map read values
  | _ -> Error "Expected a list in the station companion's reply"

let names keys row =
  let* get = exact keys row in
  Masc_result_list.iter (fun key -> Result.map ignore (nonempty (get key))) keys

let cables json =
  let+ _ = entries (names [ "id"; "from"; "to"; "wake" ]) json in
  json

let verify ~installation ~command plan =
  let* doc = document "lane.toml" plan.manifest in
  let* id = Table.required Text.slug doc "id" in
  let* actual = Table.texts Result.ok doc "command" in
  let* hooks = document "webhooks" plan.webhooks in
  let* rows = Table.items hooks "webhooks" in
  let* bindings = Masc_result_list.map (fun row ->
    let* hook = Table.table "webhook" row in
    Table.required Text.handle hook "id") rows in
  if String.equal id installation && List.equal String.equal actual command
     && bindings <> [] && List.equal String.equal bindings plan.bindings
     && Option.is_none (Json.repeated bindings)
  then Ok plan
  else Error "Radio plan does not match its command or bindings"

let response ~installation ~command ~absent json =
  let* get = exact [ "manifest"; "webhooks"; "ports"; "webhook_changes"; "patch"; "bindings";
                     "channels"; "added_cables"; "removed_cables" ] json in
  let* manifest = text (get "manifest") in
  let* webhooks = text (get "webhooks") in
  let* ports = text (get "ports") in
  let* webhook_changes = text (get "webhook_changes") in
  let* patch = match absent, get "patch" with
    | true, `Null -> Ok None
    | false, value -> Result.map Option.some (text value)
    | true, _ -> Error "An upgrade cannot restore a deleted patch" in
  let* bindings = entries nonempty (get "bindings") in
  let* channels = entries nonempty (get "channels") in
  let* added_cables = cables (get "added_cables") in
  let* removed_cables = cables (get "removed_cables") in
  verify ~installation ~command
    { manifest; webhooks; ports; webhook_changes; patch; bindings; channels; added_cables; removed_cables }

let make ~(options : Options.t) ~staging ~source ~previous ~declaration ~patch ~replacing =
  let installation = options.location.installation in
  let* template = document "lane.toml" source in
  let* template = Table.texts Result.ok template "command" in
  let* command = Options.worker_command options ~template in
  let* policy = read (staging / "patchbay.toml") in
  let* action, fields = match previous with
    | Some old ->
      let+ () = Options.check_upgrade ~installed:old.command ~planned:command in
      "upgrade", old.inputs
    | None ->
      let+ extra = match options.connect_guest, replacing, declaration with
        | [], _, _ -> Ok []
        | _ :: _, false, Some installed -> Ok [ "declaration", `String installed ]
        | _ :: _, _, _ -> Error "--connect-guest needs the existing declaration and patch" in
      "publish", [ "steer", `Bool options.steer; "review_to", strings options.review_to;
                   "connect_guests", strings options.connect_guest ] @ extra in
  let optional key = function None -> [] | Some value -> [ key, `String value ] in
  let request = [ "action", `String action; "installation", `String installation;
                  "station", `String options.station; "source", `String source;
                  "command", strings command; "policy", `String policy ] @ fields @
                optional "local_channel" options.local_channel @
                (if replacing then [] else optional "patch" patch) in
  let input = Yojson.Safe.to_string (`Assoc request) in
  let* json = invoke ~package:staging ~input [ "--plan" ] in
  response ~installation ~command ~absent:(Option.is_some previous && Option.is_none patch) json

let listener json =
  let* get = exact [ "patch"; "digest"; "inputs"; "walks" ] json in
  let* _ = nonempty (get "patch") in
  let* digest = nonempty (get "digest") in
  let* inputs = entries nonempty (get "inputs") in
  let* walks = entries (names [ "walk"; "keeper" ]) (get "walks") in
  if inputs <> [] && Text.exactly 64 Text.hexadecimal digest then Ok (walks <> [])
  else Error "Invalid presenter review route report"

let review_routes ~(options : Options.t) ~package ~replacing =
  match options.presenter_review with
  | Invitation -> Ok (`List [])
  | Patch ->
    let installation = options.location.installation in
    let args = [ "--routes"; "--config-root"; options.location.config_dir; "--installation"; installation ] @
               (if replacing then [ "--replace-station-patch" ] else []) in
    let* json = invoke ~package ~input:"" args in
    let* reachable = entries listener json in
    if List.exists Fun.id reachable then Ok json
    else Table.error "No enabled patch leads addon:%s/%s.out.exact:%s to a walk"
      installation installation (Options.review_name Patch)
