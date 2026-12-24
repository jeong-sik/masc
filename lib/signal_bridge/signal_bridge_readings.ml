module Json = Signal_triggers.Json
module Text = Signal_triggers.Text

type device = { id : string; name : string; about : (string * Yojson.Safe.t) list }

let lines text = List.map Text.strip (String.split_on_char '\n' text)

let after prefix line =
  if String.starts_with ~prefix line then
    Some (Text.strip (String.sub line (String.length prefix) (String.length line - String.length prefix)))
  else None

let lower = String.lowercase_ascii

(* Whether a text holds this part, whatever the case. *)
let holding part = Re.execp (Re.compile (Re.no_case (Re.str part)))

(* -- Listings of system_profiler. -- *)

let listing text = match Json.of_string text with
  | Ok (`Assoc listed) -> listed
  | Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | Error _ ->
    failwith "system_profiler did not write a listing"

let items key fields = match List.assoc_opt key fields with
  | Some (`List items) -> items
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None -> []

let fields : Yojson.Safe.t -> (string * Yojson.Safe.t) list = function
  | `Assoc fields -> fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> []

(* The first of these keys that holds a text. *)
let first_text keys fields =
  List.find_map (fun key -> match List.assoc_opt key fields with
      | Some (`String text) -> let text = Text.strip text in if String.equal text "" then None else Some text
      | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None -> None) keys

let text_or_null = function Some text -> `String text | None -> `Null

let bluetooth ?(more = []) id name =
  { id; name; about = [ "id", `String id; "name", `String name; "address", `String id ] @ more
                      @ [ "transport", `String "bluetooth" ] }

let bluetooth_of_system_profiler text =
  let connected = List.concat_map (fun section -> List.concat_map fields (items "device_connected" (fields section)))
      (items "SPBluetoothDataType" (listing text)) in
  List.map (fun (name, about) ->
      let about = fields about in
      let known key = Option.value (List.assoc_opt key about) ~default:`Null in
      bluetooth (Option.value (first_text [ "device_address" ] about) ~default:name) name
        ~more:[ "minor_type", known "device_minorType"; "rssi", known "device_rssi";
                "battery", known "device_batteryLevelMain" ]) connected

let bluetooth_of_bluetoothctl text =
  List.filter_map (fun line -> match Option.map (String.split_on_char ' ') (after "Device " line) with
      | Some (address :: (_ :: _ as name)) -> Some (bluetooth address (String.concat " " name))
      | Some ([] | [ _ ]) | None -> None) (lines text)

let rec ports transport node =
  let node = fields node in
  let here = match first_text [ "_name"; "device_name"; "device_name_key" ] node with
    | None -> []
    | Some name ->
      let vendor = first_text [ "vendor_id"; "vendor_name"; "vendor_name_key"; "USBDeviceKeyVendorID" ] node in
      let product = first_text [ "product_id"; "device_id"; "USBDeviceKeyProductID" ] node in
      let serial = first_text
          [ "serial_num"; "domain_uuid"; "switch_uid_key"; "USBDeviceKeySerialNumber"; "USBKeyLocationID" ] node in
      let id = String.concat "|"
          (transport :: List.filter_map Fun.id [ vendor; product; Some (Option.value serial ~default:name) ]) in
      [ { id; name;
          about = [ "id", `String id; "name", `String name; "vendor", text_or_null vendor;
                    "product", text_or_null product; "serial", text_or_null serial;
                    "transport", `String transport ] } ] in
  here @ List.concat_map (ports transport) (items "_items" node)

let ports_of_system_profiler text =
  let listed = listing text in
  List.concat_map (fun (kind, transport) -> List.concat_map (ports transport) (items kind listed))
    [ "SPThunderboltDataType", "thunderbolt"; "SPUSBDataType", "usb"; "SPUSBHostDataType", "usb" ]

(* Bus 001 Device 002: ID 1d6b:0002 Linux Foundation 2.0 root hub *)
let ports_of_lsusb text =
  List.filter_map (fun line -> match Text.split line with
      | "Bus" :: bus :: "Device" :: device :: "ID" :: ids :: name when String.ends_with ~suffix:":" device ->
        let id = Printf.sprintf "usb|%s|%s:%s" ids bus (String.sub device 0 (String.length device - 1)) in
        let name = match name with [] -> ids | _ :: _ -> String.concat " " name in
        let vendor, product = match String.index_opt ids ':' with
          | None -> ids, None
          | Some colon -> String.sub ids 0 colon, Some (String.sub ids (colon + 1) (String.length ids - colon - 1)) in
        Some { id; name; about = [ "id", `String id; "name", `String name; "vendor", `String vendor;
                                   "product", text_or_null product; "transport", `String "usb" ] }
      | _ -> None) (lines text)

(* -- Wi-Fi. -- *)

let named name = if String.equal name "" then None else Some name
let wifi_of_ipconfig text = Option.bind (List.find_map (after "SSID :") (lines text)) named

let rec wifi_interface_in = function
  | [] | [ _ ] -> None
  | port :: device :: others ->
    if String.equal port "Hardware Port: Wi-Fi" then after "Device:" device else wifi_interface_in (device :: others)

let wifi_interface text = wifi_interface_in (lines text)

(* nmcli writes a colon in a name as \: *)
let wifi_of_nmcli text =
  Option.bind (List.find_map (after "yes:") (lines text)) (fun name ->
      named (String.concat ":" (Re.split_delim (Re.compile (Re.str "\\:")) name)))

(* -- Programs that run. -- *)

let ps = [ "ps"; "-eww"; "-o"; "pid=,args=" ]

let program argument =
  let name = Filename.basename argument in
  (* A login shell names itself with a dash. *)
  if String.length name > 1 && name.[0] = '-' then String.sub name 1 (String.length name - 1) else name

(* Also when another program, such as sudo, runs the bridge. *)
let rec is_bridge = function
  | [] | [ _ ] -> false
  | first :: (second :: _ as rest) ->
    (String.equal (program first) "masc-addon-worker" && List.mem second [ "signal-hub"; "signal-send" ])
    || is_bridge rest

let processes ~own ~name text =
  let is_wanted = holding name in
  List.filter_map (fun line -> match Text.split line with
      | [] | [ _ ] -> None
      | pid :: (first :: _ as arguments) ->
        (match int_of_string_opt pid with
         | Some pid when pid <> own && not (is_bridge arguments) && not (List.equal String.equal arguments ps)
                         && is_wanted (String.concat " " arguments) -> Some (pid, program first)
         | Some _ | None -> None)) (lines text)

(* -- Power. -- *)

type power = { mains : bool option; percent : int option; charging : string option }

let within_a_hundred percent = max 0 (min 100 percent)

let whole text = match Text.ascii_number text with
  | `Number number -> Some number
  | `Not_digits | `Too_long -> None

(*  -InternalBattery-0 (id=1)	90%; discharging; 1:30 remaining present: true *)
let power_of_pmset text =
  let parts = List.concat_map (fun line -> List.map Text.strip (String.split_on_char ';' line)) (lines text) in
  let percent = List.find_map (fun part ->
      if String.ends_with ~suffix:"%" part then
        match List.rev (Text.split (String.sub part 0 (String.length part - 1))) with
        | [] -> None
        | number :: _ -> Option.map within_a_hundred (whole number)
      else None) parts in
  let charging = List.find_map (fun part -> match lower part with
      | "charging" | "discharging" | "charged" as state -> Some state
      | "finishing charge" -> Some "charging"
      | "ac attached" | "not charging" -> Some "not_charging"
      | _ -> None) parts in
  let mains = if holding "'AC Power'" text then Some true
    else if holding "'Battery Power'" text then Some false
    else None in
  { mains; percent; charging }

let power_of_sysfs supplies =
  let supplies = List.filter_map (fun read ->
      let read name = Option.map lower (read name) in
      (* The battery of a mouse is not that of the computer. *)
      if Option.equal String.equal (read "scope") (Some "device") then None
      else Option.map (fun kind -> kind, read) (read "type")) supplies in
  let batteries, chargers = List.partition (fun (kind, _) -> String.equal kind "battery") supplies in
  let percent = List.find_map (fun (_, read) ->
      Option.map within_a_hundred (Option.bind (read "capacity") whole)) batteries in
  let charging = List.find_map (fun (_, read) -> match read "status" with
      | Some ("charging" | "discharging" as state) -> Some state
      | Some "full" -> Some "charged"
      | Some "not charging" -> Some "not_charging"
      | Some _ | None -> None) batteries in
  let online = List.filter_map (fun (_, read) -> match read "online" with
      | Some "1" -> Some true
      | Some "0" -> Some false
      | Some _ | None -> None) chargers in
  let mains = match online, charging with
    | _ :: _, _ when List.mem true online -> Some true
    | _, Some "charging" -> Some true
    | _ :: _, _ | [], Some "discharging" -> Some false
    | [], (Some _ | None) -> None in
  { mains; percent; charging }
