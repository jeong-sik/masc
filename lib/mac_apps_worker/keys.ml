open Mac_apps.Mac_port
open Result.Syntax

type t = { code : int; text : string; modifiers : modifier list; elsewhere : (string * modifier list) list }

(* HIToolbox/Events.h. The names are those of a key event on the web, which
   the browser tools use, too. *)
let command = 55
let space = 49
let enter = 36
let delete_before = 51

let named =
  [ "enter", enter; "return", enter; "tab", 48; "space", space; "backspace", delete_before; "escape", 53; "esc", 53;
    "delete", 117;
    "home", 115; "end", 119; "pageup", 116; "pagedown", 121;
    "arrowleft", 123; "left", 123; "arrowright", 124; "right", 124; "arrowdown", 125; "down", 125; "arrowup", 126;
    "up", 126; "f1", 122; "f2", 120; "f3", 99; "f4", 118; "f5", 96; "f6", 97; "f7", 98; "f8", 100; "f9", 101;
    "f10", 109; "f11", 103; "f12", 111 ]

(* What a key of an American keyboard writes, alone and with Shift. *)
let written =
  [ 'a', 'A', 0; 's', 'S', 1; 'd', 'D', 2; 'f', 'F', 3; 'h', 'H', 4; 'g', 'G', 5; 'z', 'Z', 6; 'x', 'X', 7;
    'c', 'C', 8; 'v', 'V', 9; 'b', 'B', 11; 'q', 'Q', 12; 'w', 'W', 13; 'e', 'E', 14; 'r', 'R', 15; 'y', 'Y', 16;
    't', 'T', 17; '1', '!', 18; '2', '@', 19; '3', '#', 20; '4', '$', 21; '6', '^', 22; '5', '%', 23; '=', '+', 24;
    '9', '(', 25; '7', '&', 26; '-', '_', 27; '8', '*', 28; '0', ')', 29; ']', '}', 30; 'o', 'O', 31; 'u', 'U', 32;
    '[', '{', 33; 'i', 'I', 34; 'p', 'P', 35; 'l', 'L', 37; 'j', 'J', 38; '\'', '"', 39; 'k', 'K', 40; ';', ':', 41;
    '\\', '|', 42; ',', '<', 43; '/', '?', 44; 'n', 'N', 45; 'm', 'M', 46; '.', '>', 47; '`', '~', 50 ]

let key_of letter = List.find_opt (fun (alone, shifted, _) -> alone = letter || shifted = letter) written

let modifier_named name =
  match String.lowercase_ascii name with
  | "meta" | "command" | "cmd" -> Some Command
  | "shift" -> Some Shift
  | "alt" | "option" -> Some Option
  | "control" | "ctrl" -> Some Control
  | _ -> None

let modifiers = [ "Meta", Command; "Shift", Shift; "Alt", Option; "Control", Control ]

let examples = "such as Enter, Escape, ArrowDown, F5, a, Meta+s or Shift+Tab"

(* The key "+" is written after the "+" that joins it: Meta++. *)
let parts chord =
  match List.rev (String.split_on_char '+' chord) with
  | [ ""; "" ] -> [], "+"
  | "" :: "" :: before -> List.rev before, "+"
  | key :: before -> List.rev before, key
  | [] -> [], chord

let rec all_modifiers = function
  | [] -> Some []
  | name :: more ->
    (match modifier_named name, all_modifiers more with
     | Some modifier, Some rest -> Some (if List.mem modifier rest then rest else modifier :: rest)
     | None, _ | _, None -> None)

let read chord =
  let unknown = Error (Printf.sprintf "%s is not a key: name one %s" (Yojson.Safe.to_string (`String chord)) examples) in
  let before, key = parts (String.trim chord) in
  let* modifiers = match all_modifiers before with Some modifiers -> Ok modifiers | None -> unknown in
  match List.assoc_opt (String.lowercase_ascii key) named with
  | Some code -> Ok { code; text = ""; modifiers; elsewhere = [] }
  | None ->
    let found = match key with
      | "" -> None
      | key when String.length key > 1 -> None
      | key -> key_of key.[0] in
    (match found with
     | None -> unknown
     | Some (alone, shifted, code) ->
       (* A menu shows Command and s as ⌘S, so a capital says Shift only where it writes a letter. *)
       let letter = Char.lowercase_ascii shifted = alone in
       let as_command = List.mem Command modifiers || List.mem Control modifiers in
       let is_shifted = List.mem Shift modifiers in
       let shift = is_shifted || (key.[0] = shifted && not (letter && as_command)) in
       let held = if shift && not is_shifted then Shift :: modifiers else modifiers in
       (* A menu takes a shortcut only when macOS itself says what the key writes. With Control or Option that is
          something else, too: c with Control ends a command. *)
       let is_a_shortcut = List.exists (function Command | Control | Option -> true | Shift -> false) modifiers in
       let text = if is_a_shortcut then "" else String.make 1 (if shift then shifted else alone) in
       (* A sign that takes Shift here can have a key of its own there. *)
       let by_itself = if shift = is_shifted then [] else [ key, modifiers ] in
       Ok { code; text; modifiers = held; elsewhere = by_itself @ [ String.make 1 alone, held ] })

let by_place code modifiers = { code; text = ""; modifiers; elsewhere = [] }
let backspace = by_place delete_before []
let line_break = by_place enter [ Shift ]

let same one other =
  let has { modifiers; _ } held = List.mem held modifiers in
  one.code = other.code && List.for_all (has one) other.modifiers && List.for_all (has other) one.modifiers

(* An app can ask which key it was. *)
let typed letter =
  let by_itself = { code = 0; text = letter; modifiers = []; elsewhere = [ letter, [] ] } in
  if letter = " " then { by_itself with code = space }
  else if String.length letter > 1 then by_itself
  else
    match key_of letter.[0] with
    | None -> by_itself
    | Some (alone, _, code) when letter.[0] = alone -> { by_itself with code }
    | Some (alone, _, code) ->
      { by_itself with code; modifiers = [ Shift ]; elsewhere = [ letter, []; String.make 1 alone, [ Shift ] ] }
