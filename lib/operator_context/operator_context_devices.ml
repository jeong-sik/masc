(* See the interface. *)

open Operator_context_ids
module Signal = Operator_context_signal
module Fit = Operator_context_place_fit

module Account_id = struct
  type t = string

  let of_string text = if String.equal text "" then None else Some text
  let to_string account = account
  let equal = String.equal
end

module Device_label = struct
  type t = string

  (* The label goes out in Keeper output and GraphQL: a control character
     could start a line of its own there. *)
  let max_bytes = 128

  let has_control label =
    String.exists (function '\000' .. '\031' | '\127' -> true | _ -> false) label
  ;;

  let of_string text =
    let label = String.trim text in
    if String.equal label ""
       || String.length label > max_bytes
       || (not (String.is_valid_utf_8 label))
       || has_control label
    then None
    else Some label
  ;;

  let to_string label = label
end

type device =
  { id : Device_id.t
  ; account : Account_id.t
  ; label : Device_label.t
  ; place : Fit.judgement Signal.signal_state
  ; time_zone : Signal.time_zone Signal.signal_state
  ; presence : Signal.presence Signal.signal_state
  ; viewing_on : bool
  ; battery : Signal.battery Signal.signal_state
  ; network : Signal.network Signal.signal_state
  }

type error =
  | Malformed of { path : string; detail : string }
  | Store_failed of { path : string; detail : string }

let error_to_string = function
  | Malformed { path; detail } -> Printf.sprintf "operator context file %s does not read: %s" path detail
  | Store_failed { path; detail } ->
    Printf.sprintf "operator context file %s could not be read or written: %s" path detail
;;

(* ---- writing ---- *)

let state_key = "state"
let changed_at_key = "changed_at"
let reported_at_key = "reported_at"
let value_key = "value"

let encode_state encode_value = function
  | Signal.Off -> `Assoc [ state_key, `String "off" ]
  | Signal.Waiting -> `Assoc [ state_key, `String "waiting" ]
  | Signal.Reported { value; changed_at; reported_at } ->
    `Assoc
      [ state_key, `String "reported"
      ; changed_at_key, `Float changed_at
      ; reported_at_key, `Float reported_at
      ; value_key, encode_value value
      ]
;;

let fit_text = function
  | Fit.Inside -> "inside"
  | Fit.Overlapping -> "overlapping"
  | Fit.Outside -> "outside"
;;

let encode_judgement (judgement : Fit.judgement) =
  `Assoc
    [ "accuracy_m", `Float judgement.accuracy_m
    ; ( "fits"
      , `List
          (List.map
             (fun ((place : Fit.judged_place), fit) ->
               `Assoc
                 [ "name", `String place.name
                 ; "digest", `String (Agent_core_sha256.to_hex place.place_digest)
                 ; "fit", `String (fit_text fit)
                 ])
             judgement.fits) )
    ]
;;

let encode_time_zone (zone : Signal.time_zone) =
  `Assoc
    [ "name", `String (Signal.Time_zone_name.to_string zone.name)
    ; "utc_offset_minutes", `Int (Signal.Utc_offset.to_minutes zone.utc_offset)
    ]
;;

let encode_presence (presence : Signal.presence) =
  `Assoc
    [ "user", `String (Signal.user_state_to_string presence.user)
    ; "screen", `String (Signal.screen_state_to_string presence.screen)
    ]
;;

let encode_battery (battery : Signal.battery) =
  `Assoc
    [ "charging", `Bool battery.charging
    ; "level", `Float (Signal.Battery_level.to_float battery.level)
    ]
;;

let encode_network (network : Signal.network) =
  `Assoc
    [ "effective_type", `String (Signal.effective_type_to_string network.effective_type)
    ; "save_data", `Bool network.save_data
    ]
;;

let devices_key = "devices"

let encode_device device =
  `Assoc
    [ "id", `String (Device_id.to_string device.id)
    ; "account", `String device.account
    ; "label", `String device.label
    ; "place", encode_state encode_judgement device.place
    ; "time_zone", encode_state encode_time_zone device.time_zone
    ; "presence", encode_state encode_presence device.presence
    ; "viewing_on", `Bool device.viewing_on
    ; "battery", encode_state encode_battery device.battery
    ; "network", encode_state encode_network device.network
    ]
;;

let encode devices = Yojson.Safe.to_string (`Assoc [ devices_key, `List (List.map encode_device devices) ]) ^ "\n"

(* ---- reading ---- *)

(* The fields of an object, exactly these keys: one missing or one more is a
   file this server did not write. *)
let fields ~where keys = function
  | `Assoc pairs ->
    let names = List.map fst pairs in
    (match
       List.find_opt (fun key -> not (List.mem key names)) keys, List.find_opt (fun name -> not (List.mem name keys)) names
     with
     | Some missing, (_ : string option) -> Error (Printf.sprintf "%s: missing %s" where missing)
     | None, Some extra -> Error (Printf.sprintf "%s: unknown key %S" where extra)
     | None, None ->
       if List.compare_lengths names keys = 0
       then Ok (fun key -> List.assoc key pairs)
       else Error (Printf.sprintf "%s: a key twice" where))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error (Printf.sprintf "%s: not an object" where)
;;

let string ~where = function
  | `String text -> Ok text
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error (Printf.sprintf "%s: not a string" where)
;;

let bool ~where = function
  | `Bool value -> Ok value
  | `Null | `String _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error (Printf.sprintf "%s: not a boolean" where)
;;

let int ~where = function
  | `Int value -> Ok value
  | `Null | `Bool _ | `String _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error (Printf.sprintf "%s: not an integer" where)
;;

(* The encoder writes every number as a float, so an integer here is a file
   this server did not write. *)
let number ~where = function
  | `Float value when Float.is_finite value -> Ok value
  | `Float (_ : float) | `Int _ | `Null | `Bool _ | `String _ | `Intlit _ | `Assoc _ | `List _ ->
    Error (Printf.sprintf "%s: not a finite float" where)
;;

let json_list ~where = function
  | `List values -> Ok values
  | `Null | `Bool _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ ->
    Error (Printf.sprintf "%s: not a list" where)
;;

let parsed ~where = function
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s: out of range" where)
;;

let known ~where ~what = function
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s: unknown %s" where what)
;;

let ( let* ) = Result.bind

let rec all = function
  | [] -> Ok []
  | first :: rest ->
    let* first = first in
    let* rest = all rest in
    Ok (first :: rest)
;;

let decode_state ~where decode_value json =
  let* state =
    match json with
    | `Assoc pairs -> (
      match List.assoc_opt state_key pairs with
      | Some state -> string ~where state
      | None -> Error (Printf.sprintf "%s: missing %s" where state_key))
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (Printf.sprintf "%s: not an object" where)
  in
  match state with
  | "off" ->
    let* (_ : string -> Yojson.Safe.t) = fields ~where [ state_key ] json in
    Ok Signal.Off
  | "waiting" ->
    let* (_ : string -> Yojson.Safe.t) = fields ~where [ state_key ] json in
    Ok Signal.Waiting
  | "reported" ->
    let* field = fields ~where [ state_key; changed_at_key; reported_at_key; value_key ] json in
    let* changed_at = number ~where (field changed_at_key) in
    let* reported_at = number ~where (field reported_at_key) in
    let* () =
      if changed_at <= reported_at then Ok () else Error (Printf.sprintf "%s: changed after reported" where)
    in
    let* value = decode_value ~where (field value_key) in
    Ok (Signal.Reported { value; changed_at; reported_at })
  | (_ : string) -> Error (Printf.sprintf "%s: unknown state" where)
;;

let fit_of_text ~where = function
  | "inside" -> Ok Fit.Inside
  | "overlapping" -> Ok Fit.Overlapping
  | "outside" -> Ok Fit.Outside
  | (_ : string) -> Error (Printf.sprintf "%s: unknown fit" where)
;;

let decode_judgement ~where json =
  let* field = fields ~where [ "accuracy_m"; "fits" ] json in
  let* accuracy_m = number ~where (field "accuracy_m") in
  let* fits = json_list ~where (field "fits") in
  let* fits =
    all
      (List.map
         (fun fit_json ->
           let* fit_field = fields ~where [ "name"; "digest"; "fit" ] fit_json in
           let* name = string ~where (fit_field "name") in
           let* digest_hex = string ~where (fit_field "digest") in
           let* place_digest = parsed ~where (Result.to_option (Agent_core_sha256.of_hex digest_hex)) in
           let* fit_name = string ~where (fit_field "fit") in
           let* fit = fit_of_text ~where fit_name in
           Ok (name, place_digest, fit))
         fits)
  in
  match Fit.stored_judgement ~fits ~accuracy_m with
  | Some judgement -> Ok judgement
  | None -> Error (Printf.sprintf "%s: a place name or the accuracy is out of shape" where)
;;

let decode_time_zone ~where json =
  let* field = fields ~where [ "name"; "utc_offset_minutes" ] json in
  let* name = string ~where (field "name") in
  let* name = parsed ~where (Signal.Time_zone_name.of_string name) in
  let* minutes = int ~where (field "utc_offset_minutes") in
  let* utc_offset = parsed ~where (Signal.Utc_offset.of_minutes minutes) in
  Ok { Signal.name; utc_offset }
;;

let decode_presence ~where json =
  let* field = fields ~where [ "user"; "screen" ] json in
  let* user = string ~where (field "user") in
  let* user = known ~where ~what:"user state" (Signal.user_state_of_string user) in
  let* screen = string ~where (field "screen") in
  let* screen = known ~where ~what:"screen state" (Signal.screen_state_of_string screen) in
  Ok { Signal.user; screen }
;;

let decode_battery ~where json =
  let* field = fields ~where [ "charging"; "level" ] json in
  let* charging = bool ~where (field "charging") in
  let* level = number ~where (field "level") in
  let* level = parsed ~where (Signal.Battery_level.of_float level) in
  Ok { Signal.charging; level }
;;

let decode_network ~where json =
  let* field = fields ~where [ "effective_type"; "save_data" ] json in
  let* effective_type = string ~where (field "effective_type") in
  let* effective_type = known ~where ~what:"effective type" (Signal.effective_type_of_string effective_type) in
  let* save_data = bool ~where (field "save_data") in
  Ok { Signal.effective_type; save_data }
;;

let device_keys =
  [ "id"; "account"; "label"; "place"; "time_zone"; "presence"; "viewing_on"; "battery"; "network" ]
;;

let decode_device index json =
  let where = Printf.sprintf "device %d" (index + 1) in
  let* field = fields ~where device_keys json in
  let* id = string ~where (field "id") in
  let* id = parsed ~where (Device_id.of_string id) in
  let* account = string ~where (field "account") in
  let* account = parsed ~where (Account_id.of_string account) in
  let* label = string ~where (field "label") in
  let* label =
    match Device_label.of_string label with
    | Some trimmed when String.equal trimmed label -> Ok trimmed
    | Some (_ : Device_label.t) -> Error (Printf.sprintf "%s: label is not trimmed" where)
    | None -> Error (Printf.sprintf "%s: label is blank, too long, not UTF-8 or holds a control character" where)
  in
  let* place = decode_state ~where:(where ^ " place") decode_judgement (field "place") in
  let* time_zone = decode_state ~where:(where ^ " time_zone") decode_time_zone (field "time_zone") in
  let* presence = decode_state ~where:(where ^ " presence") decode_presence (field "presence") in
  let* viewing_on = bool ~where (field "viewing_on") in
  let* battery = decode_state ~where:(where ^ " battery") decode_battery (field "battery") in
  let* network = decode_state ~where:(where ^ " network") decode_network (field "network") in
  Ok { id; account; label; place; time_zone; presence; viewing_on; battery; network }
;;

(* A hand-edited file could hold one id twice; a change by id would then
   overwrite the other entry. *)
let distinct devices =
  let rec check seen = function
    | [] -> Ok devices
    | device :: rest ->
      if List.exists (fun other -> Device_id.equal other.id device.id) seen
      then Error "a device id twice"
      else if
        List.exists
          (fun other -> Account_id.equal other.account device.account && String.equal other.label device.label)
          seen
      then Error "a label twice for one account"
      else check (device :: seen) rest
  in
  check [] devices
;;

let decode text =
  if String.equal (String.trim text) ""
  then Ok []
  else (
    match Yojson.Safe.from_string text with
    (* Yojson's message can quote the file; the detail stays our own. *)
    | exception Yojson.Json_error (_ : string) -> Error "not JSON"
    | json ->
      let* field = fields ~where:"file" [ devices_key ] json in
      let* devices = json_list ~where:"file" (field devices_key) in
      let* devices = all (List.mapi decode_device devices) in
      distinct devices)
;;

(* ---- changes ---- *)

let transact ~path decide =
  match
    Operator_context_private_file.replace ~path (fun existing ->
      match decode existing with
      | Error detail -> None, Error (Malformed { path; detail })
      | Ok devices -> (
        match decide devices with
        | None, result -> None, Ok result
        | Some devices, result -> Some (encode devices), Ok result))
  with
  | Ok result -> result
  | Error detail -> Error (Store_failed { path; detail })
;;

let list ~path =
  match Operator_context_private_file.read ~path with
  | Error detail -> Error (Store_failed { path; detail })
  | Ok text -> Result.map_error (fun detail -> Malformed { path; detail }) (decode text)
;;

type registered =
  | Registered of device
  | Label_taken

let register ~path ~account label =
  transact ~path (fun devices ->
    if List.exists
         (fun device -> Account_id.equal device.account account && String.equal device.label label)
         devices
    then None, Label_taken
    else (
      let device =
        { id = Device_id.generate ()
        ; account
        ; label
        ; place = Signal.Off
        ; time_zone = Signal.Off
        ; presence = Signal.Off
        ; viewing_on = false
        ; battery = Signal.Off
        ; network = Signal.Off
        }
      in
      Some (devices @ [ device ]), Registered device))
;;

type forgotten =
  | Forgotten
  | Not_there

let forget ~path id =
  transact ~path (fun devices ->
    let kept = List.filter (fun device -> not (Device_id.equal device.id id)) devices in
    if List.compare_lengths kept devices = 0 then None, Not_there else Some kept, Forgotten)
;;

(* The caller's own device, or nothing: another account's device is not
   told apart from one that is not there. *)
let own ~account id devices =
  List.find_opt (fun device -> Device_id.equal device.id id && Account_id.equal device.account account) devices
;;

let replace devices changed =
  List.map (fun device -> if Device_id.equal device.id changed.id then changed else device) devices
;;

type switched =
  | Switched of device
  | Device_forgotten

let switch ~path ~account id change =
  transact ~path (fun devices ->
    match own ~account id devices with
    | None -> None, Device_forgotten
    | Some device ->
      let changed = change device in
      Some (replace devices changed), Switched changed)
;;

let turned_on = function
  | Signal.Off -> Signal.Waiting
  | (Signal.Waiting | Signal.Reported (_ : _ Signal.reading)) as on -> on
;;

let start_signal ~path ~account id signal =
  switch ~path ~account id (fun device ->
    match signal with
    | Signal.Place -> { device with place = turned_on device.place }
    | Signal.Time_zone -> { device with time_zone = turned_on device.time_zone }
    | Signal.Presence -> { device with presence = turned_on device.presence }
    | Signal.Viewing -> { device with viewing_on = true }
    | Signal.Battery -> { device with battery = turned_on device.battery }
    | Signal.Network -> { device with network = turned_on device.network })
;;

let stop_signal ~path ~account id signal =
  switch ~path ~account id (fun device ->
    match signal with
    | Signal.Place -> { device with place = Signal.Off }
    | Signal.Time_zone -> { device with time_zone = Signal.Off }
    | Signal.Presence -> { device with presence = Signal.Off }
    | Signal.Viewing -> { device with viewing_on = false }
    | Signal.Battery -> { device with battery = Signal.Off }
    | Signal.Network -> { device with network = Signal.Off })
;;

type report =
  | Position of Fit.judgement
  | Time_zone of Signal.time_zone
  | Presence of Signal.presence
  | Battery of Signal.battery
  | Network of Signal.network

let report_signal = function
  | Position (_ : Fit.judgement) -> Signal.Place
  | Time_zone (_ : Signal.time_zone) -> Signal.Time_zone
  | Presence (_ : Signal.presence) -> Signal.Presence
  | Battery (_ : Signal.battery) -> Signal.Battery
  | Network (_ : Signal.network) -> Signal.Network
;;

type 'refusal recorded =
  | Recorded of device
  | Signal_off
  | Report_device_forgotten
  | Not_admitted of 'refusal

let is_off = function
  | Signal.Off -> true
  | Signal.Waiting | Signal.Reported (_ : _ Signal.reading) -> false
;;

let report_signal_off device = function
  | Position (_ : Fit.judgement) -> is_off device.place
  | Time_zone (_ : Signal.time_zone) -> is_off device.time_zone
  | Presence (_ : Signal.presence) -> is_off device.presence
  | Battery (_ : Signal.battery) -> is_off device.battery
  | Network (_ : Signal.network) -> is_off device.network
;;

let apply device report ~now =
  match report with
  | Position judgement ->
    { device with place = Signal.record ~equal:Fit.same_fits device.place judgement ~now }
  | Time_zone zone ->
    { device with time_zone = Signal.record ~equal:Signal.equal_time_zone device.time_zone zone ~now }
  | Presence presence ->
    { device with presence = Signal.record ~equal:Signal.equal_presence device.presence presence ~now }
  | Battery battery ->
    { device with battery = Signal.record ~equal:Signal.equal_battery device.battery battery ~now }
  | Network network ->
    { device with network = Signal.record ~equal:Signal.equal_network device.network network ~now }
;;

let record ~path ~account id report ~now ~admit =
  transact ~path (fun devices ->
    match own ~account id devices with
    | None -> None, Report_device_forgotten
    | Some device ->
      if report_signal_off device report
      then None, Signal_off
      else (
        match admit (report_signal report) with
        | Error refusal -> None, Not_admitted refusal
        | Ok () ->
          (* Read in the file's turn, so the times follow the order the
             reports are written in. *)
          let changed = apply device report ~now:(now ()) in
          Some (replace devices changed), Recorded changed))
;;
