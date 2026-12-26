open Result.Syntax

(* A console read answers at most [entries_limit] entries, newest kept, and
   cuts each text at [text_bytes_limit] bytes: the limits of the automation
   Firefox read the cleanup removed (feac9aa2). *)
let entries_limit = 200
let text_bytes_limit = 4000
(* The browser keeps the newest 1,000 console entries of a document and
   drops older ones without a count (L9 evidence a9). *)
let browser_kept_entries = 1000
(* Room in the answer for what is not an entry: the counts, the hiding
   window and its error. *)
let fields_units = 65_536

let rules ~answer_units = `Assoc ["entries",`Int entries_limit;"textBytes",`Int text_bytes_limit;
  "answerUnits",`Int (answer_units - fields_units)]

(* ego's Page sessions hide console messages from CDP: with the hiding on,
   Runtime.consoleAPICalled never arrives, Runtime on or not. The browser
   still stores what the document writes, and Runtime.enable replays the
   stored entries, uncaught errors included, but only when Runtime was off:
   native typing leaves it on, so the read turns it off first (L9 evidence
   a2, a3). The hiding is per Page and comes back with a new SDK process
   (b1, b2). The read turns it off, replays, and turns it back on in one
   step, and says how long it was off; sites can detect automation in that
   window. Runtime stays on afterwards, as native typing leaves it; with the
   hiding on no console line reaches CDP. The events the replay caused go to
   this read through the shared drain's capture, not to the next workflow
   events step. *)
let read_source = Browser_script_source.ego_console

let script ~answer_units =
  String.concat "\n" ["const mascConsoleRules = " ^ Yojson.Safe.to_string (rules ~answer_units) ^ ";"; read_source]

type kind = Console | Javascript
type level = Lvl_log | Lvl_info | Lvl_warning | Lvl_error | Lvl_debug
type entry = { kind : kind; level : level; text : string; text_cut : bool; timestamp : int }
type hiding = Restored of { off_ms : int } | Left_off of { off_ms : int; error : string }
type read = { entries : entry list; dropped : int; malformed : int; last_malformed : string option; hiding : hiding }

let shape what = Error ("ego answered " ^ what ^ " in another shape")

let kind_to_wire = function Console -> "console" | Javascript -> "javascript"

let level_to_wire = function
  | Lvl_log -> "log"
  | Lvl_info -> "info"
  | Lvl_warning -> "warning"
  | Lvl_error -> "error"
  | Lvl_debug -> "debug"

let level_of_wire = function
  | "log" -> Some Lvl_log
  | "info" -> Some Lvl_info
  | "warning" -> Some Lvl_warning
  | "error" -> Some Lvl_error
  | "debug" -> Some Lvl_debug
  | _ -> None

let entry_of = function
  | `Assoc fields when String_assoc.keys_are ["type";"level";"text";"textCut";"timestamp"] fields ->
    (match List.assoc "type" fields, List.assoc "level" fields, List.assoc "text" fields,
           List.assoc "textCut" fields, List.assoc "timestamp" fields with
     | `String kind, `String level_raw, `String text, `Bool text_cut, `Int timestamp
       when timestamp >= 0 && String.length text <= text_bytes_limit && String.is_valid_utf_8 text ->
       (match level_of_wire level_raw with
        | None -> shape "a console entry kind"
        | Some level ->
          if String.equal kind "console" then
            Ok {kind = Console; level; text; text_cut; timestamp}
          else if String.equal kind "javascript" && level = Lvl_error then
            Ok {kind = Javascript; level; text; text_cut; timestamp}
          else shape "a console entry kind")
     | _ -> shape "a console entry")
  | _ -> shape "a console entry"

let hiding_of = function
  | `Assoc fields when String_assoc.keys_are ["offMs";"restored"] fields ->
    (match List.assoc "offMs" fields, List.assoc "restored" fields with
     | `Int off_ms, `Bool true when off_ms >= 0 -> Ok (Restored {off_ms})
     | _ -> shape "the console hiding window")
  | `Assoc fields when String_assoc.keys_are ["offMs";"restored";"error"] fields ->
    (match List.assoc "offMs" fields, List.assoc "restored" fields, List.assoc "error" fields with
     | `Int off_ms, `Bool false, `String error when off_ms >= 0 -> Ok (Left_off {off_ms; error})
     | _ -> shape "the console hiding window")
  | _ -> shape "the console hiding window"

let of_json = function
  | `Assoc fields when String_assoc.keys_are ["entries";"dropped";"malformedEvents";"hiding"] fields ->
    (match List.assoc "entries" fields, List.assoc "dropped" fields, List.assoc "malformedEvents" fields with
     | `List rows, `Int dropped, `Assoc malformed
       when List.length rows <= entries_limit && dropped >= 0 && String_assoc.keys_are ["count";"last"] malformed ->
       let* malformed, last_malformed = match List.assoc "count" malformed, List.assoc "last" malformed with
         | `Int count, `Null when count = 0 -> Ok (count, None)
         | `Int count, `String reason when count > 0 -> Ok (count, Some reason)
         | _ -> shape "the malformed event count" in
       let* entries = List.fold_right (fun row collected ->
           let* collected = collected in
           let* entry = entry_of row in
           Ok (entry :: collected)) rows (Ok []) in
       let* hiding = hiding_of (List.assoc "hiding" fields) in
       Ok {entries; dropped; malformed; last_malformed; hiding}
     | _ -> shape "a console read")
  | _ -> shape "a console read"

let left_off_note =
  "ego's console hiding for this tab is still off, so sites can detect automation; \
   it comes back with the next console read or when the ego SDK process ends (sdkProcessStartedAt changes)"

let entry_json {kind; level; text; text_cut; timestamp} =
  `Assoc ["type",`String (kind_to_wire kind);"level",`String (level_to_wire level);"text",`String text;
          "textCut",`Bool text_cut;"timestamp",`Int timestamp]

let hiding_json = function
  | Restored {off_ms} -> `Assoc ["offMs",`Int off_ms;"restored",`Bool true]
  | Left_off {off_ms; error} ->
    `Assoc ["offMs",`Int off_ms;"restored",`Bool false;"error",`String error;"note",`String left_off_note]

(* Rebuilt from what was parsed, so a field the script did not name never
   reaches the caller. *)
let to_json ~tab {entries; dropped; malformed; last_malformed; hiding} =
  `Assoc ["tabId",`Int tab;"entries",`List (List.map entry_json entries);"dropped",`Int dropped;
          "malformedEvents",`Assoc ["count",`Int malformed;"last",(match last_malformed with Some reason -> `String reason | None -> `Null)];
          "hiding",hiding_json hiding]

let receipt ~tab value = Result.map (to_json ~tab) (of_json value)
