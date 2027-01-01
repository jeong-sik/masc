open Mac_apps.Mac_port

(* What macOS tells here has its letters whole. A Keeper, and the name of a file, can have them taken apart. *)
let composed text = Uunf_string.normalize_utf_8 `NFC text
let same_text one other = String.equal (composed one) (composed other)
let same_name one other = same_text (String.lowercase_ascii one) (String.lowercase_ascii other)
let contains text part = String_util.contains_substring_ci text (composed part)

let cut_at most text =
  let more = " …" in
  if String.length text <= most then text
  else String_util.utf8_prefix ~max_bytes:(most - String.length more) text ^ more

(* As JSON writes it: a line break in it does not break the line. *)
let quoted ~most text = Yojson.Safe.to_string (`String (cut_at most text))

let longest_name = 160
let longest_value = 400
let name text = quoted ~most:longest_name text

let called ?number { Tree.called; name = its_name; value = _; turns = _; marks = _; row = _ } =
  let number = Option.fold number ~none:"" ~some:(Printf.sprintf "[%d] ") in
  number ^ called ^ if its_name = "" then "" else " " ^ name its_name

let mark = function
  | Tree.Disabled -> "disabled"
  | Enablement_unknown -> "enabled state unknown"
  | Focused -> "focused"
  | Selected -> "selected"

let held ~most value = if value = "" then "" else " = " ^ quoted ~most value

let state { Tree.called = _; name = _; value; turns = _; marks; row = _ } =
  held ~most:longest_value value ^ String.concat "" (List.map (fun it -> ", " ^ mark it) marks)

let known ?number ({ Tree.value; row; _ } as told) =
  called ?number told ^ held ~most:longest_name value ^ if row = "" then "" else " in the row " ^ name row

(* What a thing holds can be another a moment later. It counts where it says what a press does, and where there is no
   name to know the thing by. *)
let which ?number (told : Tree.told) =
  known ?number (if told.turns || told.name = "" then told else { told with value = "" })

let at ({ x; y } : point) = Printf.sprintf "%.0f,%.0f" x y

let seconds time = Printf.sprintf "%.1f s" time

let titled (window : window) =
  Printf.sprintf "window %d%s" window.number (if window.title = "" then "" else " " ^ name window.title)
