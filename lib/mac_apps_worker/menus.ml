open Mac_apps.Mac_port
open Result.Syntax

type 'element entry = {
  element : 'element;
  title : string;
  enabled : bool;
  marked : bool;
  shortcut : string option;
  opens : 'element option;
}

(* AXAttributeConstants.h: the bits of AXMenuItemCmdModifiers. *)
let with_shift = 1
let with_option = 2
let with_control = 4
let without_command = 8

(* As a keyboard.press step takes it. *)
let shortcut key held =
  let bit mask name = if held land mask = 0 then "" else name ^ "+" in
  let chord =
    bit with_control "Control" ^ bit with_option "Alt" ^ bit with_shift "Shift"
    ^ (if held land without_command = 0 then "Meta+" else "") ^ key in
  if key <> "" && Result.is_ok (Keys.read chord) then Some chord else None

(* People write three dots where a title has one sign, and do not mind capitals. *)
let alike title =
  String.lowercase_ascii (String_util.replace_substring ~needle:"…" ~by:"..." (String.trim title))

let line entry =
  Words.name entry.title
  ^ (if Option.is_some entry.opens then " >" else "")
  ^ Option.fold entry.shortcut ~none:"" ~some:(fun keys -> ", " ^ keys)
  ^ (if entry.marked then ", checked" else "")
  ^ if entry.enabled then "" else ", disabled"

let most_named = 40

let titles entries =
  let shown = List.map (fun entry -> Words.name entry.title) (List.take most_named entries) in
  String.concat ", " shown ^ if List.compare_length_with entries most_named > 0 then " and more" else ""

module Make (Mac : S) = struct
  let attributes =
    [ "AXTitle"; "AXEnabled"; "AXMenuItemMarkChar"; "AXMenuItemCmdChar"; "AXMenuItemCmdModifiers"; "AXChildren" ]

  (* An app that hangs is asked once, and not for each of them. *)
  let rec menu_in = function
    | [] -> None
    | child :: others ->
      (match Mac.read child [ "AXRole" ] with
       | Ok [ role ] when Tree.text role = Tree.menu -> Some child
       | Error No_answer -> None
       | Ok _ | Error (Gone | Not_offered | Code _) -> menu_in others)

  let children element = match Mac.read element [ "AXChildren" ] with
    | Ok [ children ] -> Ok (Value.elements children)
    | Error No_answer -> Error Tree.no_answer
    | Ok _ | Error (Gone | Not_offered | Code _) -> Ok []

  let menu_of element = Option.bind (Result.to_option (children element)) menu_in

  let rec entries_among = function
    | [] -> Ok []
    | element :: others ->
      (match Mac.read element attributes with
       | Error No_answer -> Error Tree.no_answer
       | Ok [ title; enabled; mark; key; held; children ] when Tree.text title <> "" ->
         let held = Option.fold (Value.number held) ~none:0 ~some:Float.to_int in
         let entry =
           { element; title = Tree.text title; enabled = Option.value (Value.flag enabled) ~default:true;
             marked = Tree.text mark <> ""; shortcut = shortcut (Tree.text key) held;
             opens = menu_in (Value.elements children) } in
         Result.map (List.cons entry) (entries_among others)
       (* A line between two groups of items is an item without a title. *)
       | Ok _ | Error (Gone | Not_offered | Code _) -> entries_among others)

  let entries menu = Result.bind (children menu) entries_among

  let bar app =
    let none = "the app shows no menu bar" in
    match Mac.read app [ "AXMenuBar" ] with
    | Ok [ bar ] -> Option.to_result (Value.element bar) ~none
    | Error No_answer -> Error Tree.no_answer
    | Ok _ | Error (Gone | Not_offered | Code _) -> Error none

  let titled title entries =
    match List.find_opt (fun entry -> String.equal entry.title title) entries with
    | Some _ as found -> found
    | None -> List.find_opt (fun entry -> String.equal (alike entry.title) (alike title)) entries

  let rec entries_at menu ~above = function
    | [] -> entries menu
    | title :: further ->
      let* { opens; title; _ } = entry_at menu ~above title in
      let* below = Option.to_result opens ~none:(Printf.sprintf "%s opens no menu" (Words.name title)) in
      entries_at below ~above:(Words.name title) further

  and entry_at menu ~above title =
    let* entries = entries menu in
    Option.to_result (titled title entries)
      ~none:(if entries = [] then Printf.sprintf "%s has no items" above
             else Printf.sprintf "there is no %s in %s, which has %s" (Words.name title) above (titles entries))

  let find menu ~above path =
    let rec down menu ~above = function
      | [] -> Error "the path names no item"
      | [ title ] ->
        let* entry = entry_at menu ~above title in
        (match entry.opens with
         | Some below ->
           let* entries = entries below in
           Error (Printf.sprintf "%s opens a menu: name an item of it, too. It has %s" (Words.name entry.title)
                    (titles entries))
         | None when not entry.enabled -> Error (Words.name entry.title ^ " is disabled")
         | None -> Ok entry)
      | title :: further ->
        let* { opens; title; _ } = entry_at menu ~above title in
        let* below = Option.to_result opens ~none:(Printf.sprintf "%s opens no menu" (Words.name title)) in
        down below ~above:(Words.name title) further in
    down menu ~above path

  let rec with_shortcut menu key =
    let is_it chord = Result.fold (Keys.read chord) ~ok:(Keys.same key) ~error:(Fun.const false) in
    let found entry = match entry.opens with
      | Some below -> Option.map (fun (path, item) -> entry.title :: path, item) (with_shortcut below key)
      | None when entry.enabled && Option.fold entry.shortcut ~none:false ~some:is_it -> Some ([ entry.title ], entry)
      | None -> None in
    Option.bind (Result.to_option (entries menu)) (List.find_map found)
end
