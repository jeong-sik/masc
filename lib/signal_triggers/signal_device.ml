type bus = Thunderbolt | Usb

type t =
  | Bluetooth_profiled of {
      address : string;
      name : string;
      minor_type : Yojson.Safe.t;
      rssi : Yojson.Safe.t;
      battery : Yojson.Safe.t;
    }
  | Bluetooth_listed of { address : string; name : string }
  | Bus_profiled of { bus : bus; name : string; vendor : string option; product : string option; serial : string option }
  | Usb_listed of { bus_number : string; device_number : string; vid_pid : string; name : string }

let bus_name = function Thunderbolt -> "thunderbolt" | Usb -> "usb"
let bluetooth = "bluetooth"
let id_separator = "|"
let colon = ':'
let numbers_separator = String.make 1 colon

let id = function
  | Bluetooth_profiled { address; _ } | Bluetooth_listed { address; _ } -> address
  | Bus_profiled { bus; name; vendor; product; serial } ->
    String.concat id_separator
      (bus_name bus :: List.filter_map Fun.id [ vendor; product; Some (Option.value serial ~default:name) ])
  | Usb_listed { bus_number; device_number; vid_pid; _ } ->
    String.concat id_separator [ bus_name Usb; vid_pid; bus_number ^ numbers_separator ^ device_number ]

let name = function
  | Bluetooth_profiled { name; _ } | Bluetooth_listed { name; _ } | Bus_profiled { name; _ } | Usb_listed { name; _ } -> name

module Ids = Map.Make (String)

(* Each device with the position its id first took. *)
type devices = { by_id : (int * t) Ids.t; next : int }

let empty = { by_id = Ids.empty; next = 0 }

let add devices device =
  let key = id device in
  match Ids.find_opt key devices.by_id with
  | Some (position, _) -> { devices with by_id = Ids.add key (position, device) devices.by_id }
  | None -> { by_id = Ids.add key (devices.next, device) devices.by_id; next = devices.next + 1 }

let to_list devices =
  Ids.bindings devices.by_id
  |> List.map snd
  |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
  |> List.map snd

let mem devices device = Ids.mem (id device) devices.by_id

(* Every JSON value but an object, and every one but a list: what a
   reader that wants one passes over. *)
type not_object =
  [ `Null | `Bool of bool | `Int of int | `Intlit of string | `Float of float | `String of string | `List of Yojson.Safe.t list ]

type not_list =
  [ `Null
  | `Bool of bool
  | `Int of int
  | `Intlit of string
  | `Float of float
  | `String of string
  | `Assoc of (string * Yojson.Safe.t) list ]

(* JSON as Python's dict.get read it. *)
let member key : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | #not_object -> `Null

let list_of : Yojson.Safe.t -> Yojson.Safe.t list option = function `List items -> Some items | #not_list -> None

let python_true = "True"

(* str(value) for a value Python's [or] took: [None] for one it skipped
   (empty, zero, false, null) and, on purpose, for a list or object. *)
let text_of : Yojson.Safe.t -> string option = function
  | `String "" | `Int 0 | `Bool false | `Null -> None
  | `Float value when Float.equal value 0. -> None
  | `String text -> Some text
  | `Int value -> Some (Int.to_string value)
  | `Intlit text -> Some text
  | `Bool true -> Some python_true
  | `Float _ as number -> Result.to_option (Signal_json.to_string number)
  | `List _ | `Assoc _ -> None

(* str(a or b or "").strip(), [None] when that is empty. *)
let first_text node keys =
  match List.find_map (fun key -> text_of (member key node)) keys with
  | Some text -> ( match Signal_text.strip text with "" -> None | text -> Some text)
  | None -> None

let fold_list f acc value = match list_of value with Some items -> List.fold_left f acc items | None -> acc

let of_json raw read = Result.map read (Signal_json.of_string (Signal_text.decode_replace raw))

let bluetooth_sections = "SPBluetoothDataType"
let thunderbolt_nodes = "SPThunderboltDataType"
let usb_nodes = "SPUSBDataType"
let connected_key = "device_connected"
let address_key = "device_address"
let minor_type_key = "device_minorType"
let rssi_key = "device_rssi"
let battery_key = "device_batteryLevelMain"

let profiled_bluetooth devices (name, info) =
  match info with
  | `Assoc _ ->
    let address = Signal_text.strip (Option.value (text_of (member address_key info)) ~default:name) in
    add devices
      (Bluetooth_profiled
         {
           address;
           name;
           minor_type = member minor_type_key info;
           rssi = member rssi_key info;
           battery = member battery_key info;
         })
  | #not_object -> devices

let of_macos_bluetooth raw =
  of_json raw @@ fun data ->
  fold_list
    (fun devices section ->
      match section with
      | `Assoc _ ->
        let connected = match member connected_key section with `Null -> `List [] | value -> value in
        fold_list
          (fun devices entry -> match entry with `Assoc fields -> List.fold_left profiled_bluetooth devices fields | #not_object -> devices)
          devices connected
      | #not_object -> devices)
    empty (member bluetooth_sections data)

let name_keys = [ "_name"; "device_name" ]
let vendor_keys = [ "vendor_id"; "vendor_name" ]
let product_keys = [ "product_id"; "device_id" ]
let serial_keys = [ "serial_num"; "domain_uuid" ]
let child_keys = [ "_items"; "items" ]

let rec collect bus devices node =
  match node with
  | `Assoc fields ->
    let vendor = first_text node vendor_keys
    and product = first_text node product_keys
    and serial = first_text node serial_keys in
    let qualifies =
      match bus with
      | Thunderbolt -> true
      | Usb -> Option.is_some vendor || Option.is_some product || Option.is_some serial in
    let devices =
      match first_text node name_keys with
      | Some name when qualifies -> add devices (Bus_profiled { bus; name; vendor; product; serial })
      | Some _ | None -> devices in
    List.fold_left
      (fun devices key -> match List.assoc_opt key fields with Some children -> fold_list (collect bus) devices children | None -> devices)
      devices child_keys
  | #not_object -> devices

let of_macos_hardware raw =
  of_json raw @@ fun data ->
  let devices = fold_list (collect Thunderbolt) empty (member thunderbolt_nodes data) in
  fold_list (collect Usb) devices (member usb_nodes data)

(* A run at the start of [text] whose characters satisfy [keep]: the run
   and what follows it. *)
let span keep text =
  let length = String.length text in
  let rec go index =
    if index >= length then index
    else
      let decode = String.get_utf_8_uchar text index in
      if Uchar.utf_decode_is_valid decode && keep (Uchar.utf_decode_uchar decode) then
        go (index + Uchar.utf_decode_length decode)
      else index in
  let stop = go 0 in
  (String.sub text 0 stop, String.sub text stop (length - stop))

let literal word text =
  if String.starts_with ~prefix:word text then Some (String.sub text (String.length word) (String.length text - String.length word))
  else None

(* [\s+] then the rest; [\d+] then the rest: [None] when the run is empty. *)
let spaces text = match span Signal_text.is_space text with "", _ -> None | _, rest -> Some rest
let digits text = match span (fun u -> Option.is_some (Signal_text.decimal u)) text with "", _ -> None | run, rest -> Some (run, rest)

let is_ascii_hex_or_colon u =
  Uchar.is_char u
  && match Uchar.to_char u with '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | c -> Char.equal c colon

let address_length = 17

(* Where the last character of valid UTF-8 text starts. *)
let last_character text =
  let rec go index last =
    if index >= String.length text then last
    else go (index + Uchar.utf_decode_length (String.get_utf_8_uchar text index)) (Some index) in
  go 0 None

let device_word = "Device"
let bus_word = "Bus"
let id_word = "ID"

(* re.match(r"^\s*Device\s+([0-9A-Fa-f:]{17})\s+(.+?)\s*$", line) *)
let bluetoothctl_line line =
  let ( let* ) = Option.bind in
  let* rest = literal device_word (Signal_text.lstrip line) in
  let* rest = spaces rest in
  let address, rest = span is_ascii_hex_or_colon rest in
  if String.length address < address_length then None
  else
    let address, rest =
      (String.sub address 0 address_length, String.sub address address_length (String.length address - address_length) ^ rest) in
    let leading, after = span Signal_text.is_space rest in
    if String.length after > 0 then
      if String.length leading = 0 then None else Some (Bluetooth_listed { address; name = Signal_text.strip after })
    else
      (* All whitespace: [\s+] gives its last character back to [.+?],
         so two characters at least are needed. *)
      match last_character leading with
      | Some start when start > 0 -> Some (Bluetooth_listed { address; name = String.sub leading start (String.length leading - start) })
      | Some _ | None -> None

let of_lines read raw =
  List.fold_left
    (fun devices line -> match read line with Some device -> add devices device | None -> devices)
    empty
    (Signal_text.splitlines (Signal_text.decode_replace raw))
let of_bluetoothctl = of_lines bluetoothctl_line

(* re.match(r"^Bus\s+(\d+)\s+Device\s+(\d+):\s+ID\s+([0-9a-fA-F:]+)\s*(.*)$", line.strip()) *)
let lsusb_line line =
  let ( let* ) = Option.bind in
  let* rest = literal bus_word (Signal_text.strip line) in
  let* rest = spaces rest in
  let* bus_number, rest = digits rest in
  let* rest = spaces rest in
  let* rest = literal device_word rest in
  let* rest = spaces rest in
  let* device_number, rest = digits rest in
  let* rest = literal numbers_separator rest in
  let* rest = spaces rest in
  let* rest = literal id_word rest in
  let* rest = spaces rest in
  let vid_pid, rest = span is_ascii_hex_or_colon rest in
  if String.length vid_pid = 0 then None
  else
    let name = Signal_text.strip rest in
    Some (Usb_listed { bus_number; device_number; vid_pid; name = (if String.length name = 0 then vid_pid else name) })

let of_lsusb = of_lines lsusb_line

type change = Connected of t | Disconnected of t

let diff ~name_filter ~previous current =
  let needle =
    Option.bind name_filter (fun text -> match Signal_text.strip (Signal_text.lower text) with "" -> None | needle -> Some needle) in
  let wanted device =
    match needle with
    | None -> true
    | Some needle ->
      Signal_text.occurs ~sub:needle (Signal_text.lower (name device)) || Signal_text.occurs ~sub:needle (Signal_text.lower (id device)) in
  let changes make from other = List.filter_map (fun device -> if (not (mem other device)) && wanted device then Some (make device) else None) (to_list from) in
  changes (fun device -> Connected device) current previous @ changes (fun device -> Disconnected device) previous current

let text_or_null = function Some text -> `String text | None -> `Null

let device_fields device =
  let transport, middle =
    match device with
    | Bluetooth_profiled { address; minor_type; rssi; battery; _ } ->
      (bluetooth, [ ("address", `String address); ("minor_type", minor_type); ("rssi", rssi); ("battery", battery) ])
    | Bluetooth_listed { address; _ } -> (bluetooth, [ ("address", `String address) ])
    | Bus_profiled { bus; vendor; product; serial; _ } ->
      (bus_name bus, [ ("vendor", text_or_null vendor); ("product", text_or_null product); ("serial", text_or_null serial) ])
    | Usb_listed { vid_pid; _ } ->
      let vendor, product =
        match String.split_on_char colon vid_pid with
        | vendor :: product :: _ -> (vendor, `String product)
        | [ vendor ] -> (vendor, `Null)
        | [] -> (vid_pid, `Null) in
      (bus_name Usb, [ ("vendor", `String vendor); ("product", product) ]) in
  `Assoc ((("id", `String (id device)) :: ("name", `String (name device)) :: middle) @ [ ("transport", `String transport) ])

let signal change =
  let event, device = match change with Connected device -> ("connected", device) | Disconnected device -> ("disconnected", device) in
  let kind =
    match device with
    | Bluetooth_profiled _ | Bluetooth_listed _ -> Signal_kind.Bluetooth
    | Bus_profiled _ | Usb_listed _ -> Signal_kind.Thunderbolt_usb in
  (kind, [ ("event", `String event); ("device", device_fields device) ])
