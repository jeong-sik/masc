type source = Ac | Battery | Unknown
type charging = Charging | Discharging | Charged | Not_charging
type t = { source : source; percent : int option; charging : charging option }

let unknown = { source = Unknown; percent = None; charging = None }
let full = 100
let clamp value = max 0 (min full value)

let ac_marker = "'AC Power'"
let battery_marker = "'Battery Power'"
let percent_sign = '%'
let max_percent_digits = 3
let decimal_base = 10

(* re.search(r"(\d{1,3})%"): the first run of decimal digits followed by
   [%], its last three digits at most. *)
let pmset_percent text =
  let length = String.length text in
  let rec scan index run =
    if index >= length then None
    else
      let decode = String.get_utf_8_uchar text index in
      let size = Uchar.utf_decode_length decode in
      let digit = if Uchar.utf_decode_is_valid decode then Signal_text.decimal (Uchar.utf_decode_uchar decode) else None in
      match digit with
      | Some value -> scan (index + size) (value :: run)
      | None ->
        match run with
        | _ :: _ when Char.equal text.[index] percent_sign ->
          let last_digits = List.rev (List.filteri (fun position _ -> position < max_percent_digits) run) in
          Some (List.fold_left (fun total digit -> (total * decimal_base) + digit) 0 last_digits)
        | _ :: _ | [] -> scan (index + size) [] in
  scan 0 []

(* Only U+212A and U+0130 lowercase to text with ASCII letters, to k and
   to i before U+0307. None of these words has a k or ends in i, so the
   ASCII lowercase finds them where str.lower() does. *)
let discharging_word = "discharging"
let not_charging_word = "not charging"
let charged_word = "charged"
let charging_word = "charging"
let full_word = "full"

let pmset_charging text =
  let lower = String.lowercase_ascii text in
  let holds word text = Signal_text.occurs ~sub:word text in
  let without word text =
    (* str.replace(word, ""): every occurrence, left to right. *)
    let buffer = Buffer.create (String.length text) in
    let length = String.length word in
    let rec go index =
      if index <= String.length text - length && String.equal (String.sub text index length) word then go (index + length)
      else if index < String.length text then (Buffer.add_char buffer text.[index]; go (index + 1)) in
    go 0;
    Buffer.contents buffer in
  if holds discharging_word lower then Some Discharging
  else if holds not_charging_word lower then Some Not_charging
  else if holds charged_word lower && not (holds charging_word (without charged_word lower)) then Some Charged
  else if holds charging_word lower then Some Charging
  else None

(* Python read the output as text: bytes that are not UTF-8 replaced and
   CR turned into LF. Neither changes what these checks find, which look
   for ASCII text with no line break and for digits before a percent
   sign, so the bytes are read as they came. *)
let of_pmset text =
  let source =
    if Signal_text.occurs ~sub:ac_marker text then Ac else if Signal_text.occurs ~sub:battery_marker text then Battery else Unknown in
  { source; percent = Option.map clamp (pmset_percent text); charging = pmset_charging text }

type supply = {
  name : string;
  kind : string option;
  scope : string option;
  online : string option;
  capacity : string option;
  status : string option;
}

let external_kinds = [ "mains"; "usb"; "usb_c"; "usb_pd"; "usb_pd_drp"; "usb_dcp"; "usb_cdp"; "wireless" ]
let battery_kind = "battery"
let peripheral_scope = "device"
let online_text = "1"
let offline_text = "0"

let sysfs_read_limit = 256

(* A file as _read_small_sysfs gave it: its first bytes decoded and
   stripped. *)
let file_text = function
  | Some bytes ->
    let read = String.sub bytes 0 (min sysfs_read_limit (String.length bytes)) in
    Some (Signal_text.strip (Signal_text.decode_replace read))
  | None -> None

(* (file or "").lower(): the same equalities as str.lower(), for the
   reason given at pmset_charging. An absent file and an empty one equal
   no word. *)
let lowered file = Option.map String.lowercase_ascii (file_text file)

(* cap.isascii() and cap.isdigit(), then int(cap) held to 0..100. A file
   cut at sysfs_read_limit bytes is never `Too_long. *)
let capacity_of text =
  match Signal_text.ascii_number text with `Number value -> Some (clamp value) | `Not_digits | `Too_long -> None

(* A sysfs status file's words, lowercased. *)
let status_words =
  [ (charging_word, Charging); (discharging_word, Discharging); (full_word, Charged); (not_charging_word, Not_charging) ]

let status_of text = List.assoc_opt text status_words

let of_supplies supplies =
  let step (online, percent, charging) supply =
    if Option.equal String.equal (lowered supply.scope) (Some peripheral_scope) then (online, percent, charging)
    else
      match lowered supply.kind with
      | Some kind when List.mem kind external_kinds ->
        let online =
          match file_text supply.online with
          | Some text when String.equal text online_text -> Some true
          | Some text when String.equal text offline_text && Option.is_none online -> Some false
          | Some _ | None -> online in
        (online, percent, charging)
      | Some kind when String.equal kind battery_kind ->
        let percent =
          match Option.bind (file_text supply.capacity) capacity_of with Some value -> Some value | None -> percent in
        let charging = match Option.bind (lowered supply.status) status_of with Some state -> Some state | None -> charging in
        (online, percent, charging)
      | Some _ | None -> (online, percent, charging) in
  let by_name = List.stable_sort (fun a b -> String.compare a.name b.name) supplies in
  let online, percent, charging = List.fold_left step (None, None, None) by_name in
  let source =
    match online, charging with
    | Some true, _ | _, Some Charging -> Ac
    | Some false, _ | _, Some Discharging -> Battery
    | None, (Some (Charged | Not_charging) | None) -> Unknown in
  { source; percent; charging }

type threshold = int

let lowest_threshold = 1
let highest_threshold = 99
let threshold value = if value >= lowest_threshold && value <= highest_threshold then Some value else None

type event = Source_changed of { previous : source; now : t } | Battery_low of { now : t; threshold : threshold }

let hysteresis = 5

let equal_source a b =
  match a, b with
  | Ac, Ac | Battery, Battery | Unknown, Unknown -> true
  | Ac, (Battery | Unknown) | Battery, (Ac | Unknown) | Unknown, (Ac | Battery) -> false

let diff threshold ~reported ~previous now =
  let changed =
    match previous.source, now.source with
    | (Ac | Battery), (Ac | Battery) when not (equal_source previous.source now.source) -> true
    | (Ac | Battery | Unknown), (Ac | Battery | Unknown) -> false in
  let source_events = if changed then [ Source_changed { previous = previous.source; now } ] else [] in
  let reported = if changed && equal_source now.source Ac then false else reported in
  match threshold, now.percent with
  | Some threshold, Some percent ->
    if equal_source now.source Battery && percent <= threshold && not reported then (source_events @ [ Battery_low { now; threshold } ], true)
    else if percent >= threshold + hysteresis then (source_events, false)
    else (source_events, reported)
  | Some _, None | None, (Some _ | None) -> (source_events, reported)

type watch = { threshold : threshold option; last : t option; reported : bool }

let watch threshold = { threshold; last = None; reported = false }

let low_on_battery threshold state =
  match threshold, state.percent with
  | Some threshold, Some percent -> equal_source state.source Battery && percent <= threshold
  | Some _, None | None, (Some _ | None) -> false

let observe watch now =
  match watch.last with
  | None -> ({ watch with last = Some now; reported = low_on_battery watch.threshold now }, [])
  | Some previous when equal_source now.source Unknown && not (equal_source previous.source Unknown) -> (watch, [])
  | Some previous ->
    let events, reported = diff watch.threshold ~reported:watch.reported ~previous now in
    ({ watch with last = Some now; reported }, events)

let source_name = function Ac -> "ac" | Battery -> "battery" | Unknown -> "unknown"

let charging_name = function
  | Charging -> "charging"
  | Discharging -> "discharging"
  | Charged -> "charged"
  | Not_charging -> "not_charging"

let transport = "power_battery"
let int_or_null = function Some value -> `Int value | None -> `Null
let charging_field state = ("charging_status", match state.charging with Some state -> `String (charging_name state) | None -> `Null)

let signal event =
  let name, fields =
    match event with
    | Source_changed { previous; now } ->
      ( "power_source_changed",
        [ ("previous_source", `String (source_name previous)); ("source", `String (source_name now.source)); ("percent", int_or_null now.percent); charging_field now ] )
    | Battery_low { now; threshold } ->
      ( "battery_low",
        [ ("source", `String (source_name now.source)); ("percent", int_or_null now.percent); ("threshold", `Int threshold); charging_field now ] ) in
  (Signal_kind.Power_battery, ("transport", `String transport) :: ("event", `String name) :: fields)
