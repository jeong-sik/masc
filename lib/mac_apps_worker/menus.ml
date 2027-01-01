open Mac_apps.Mac_port
open Result.Syntax

type 'element entry = {
  element : 'element;
  title : string;
  enabled : bool option;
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
let shortcut key bits =
  let known = with_shift lor with_option lor with_control lor without_command in
  match Value.number bits with
  | Some bits when Float.is_integer bits && bits >= 0. && bits <= Float.of_int known ->
    let held = Float.to_int bits in
    let bit mask name = if held land mask = 0 then "" else name ^ "+" in
    let chord =
      bit with_control "Control" ^ bit with_option "Alt" ^ bit with_shift "Shift"
      ^ (if held land without_command = 0 then "Meta+" else "") ^ key in
    if key <> "" && Result.is_ok (Keys.read chord) then Some chord else None
  | None | Some _ -> None

(* People write three dots where a title has one sign, and do not mind capitals. *)
let alike title =
  String.lowercase_ascii (String_util.replace_substring ~needle:"…" ~by:"..." (String.trim title))

let line entry =
  Words.name entry.title
  ^ (if Option.is_some entry.opens then " >" else "")
  ^ Option.fold entry.shortcut ~none:"" ~some:(fun keys -> ", " ^ keys)
  ^ (if entry.marked then ", checked" else "")
  ^ (match entry.enabled with
    | Some true -> ""
    | Some false -> ", disabled"
    | None -> ", availability unknown")

let most_named = 40

let titles entries =
  let shown = List.map (fun entry -> Words.name entry.title) (List.take most_named entries) in
  String.concat ", " shown ^ if List.compare_length_with entries most_named > 0 then " and more" else ""

module Make (Mac : S) = struct
  let attributes =
    [ "AXTitle"; "AXEnabled"; "AXMenuItemMarkChar"; "AXMenuItemCmdChar"; "AXMenuItemCmdModifiers"; "AXChildren" ]

  let unread = "the app did not report all menu items"

  (* The absence of a submenu is normal for an item. An unread child might
     instead be the menu that would make it a container, not a command. *)
  let elements = function
    | Many values ->
        let children = Value.elements (Many values) in
        if List.length children = Array.length values then Ok children else Error unread
    | Nothing -> Ok []
    | Unread | Element _ | Number _ | Flag _ | Text _ | Place _ | Extent _ | Span _ -> Error unread

  let menu_in children =
    let rec search found = function
      | [] -> Ok found
      | child :: others ->
        (match Mac.read child [ "AXRole" ] with
         | Ok [ role ] ->
             (match Value.text role with
              | Some name when name = Tree.menu ->
                  if Option.is_some found then Error "the app reported more than one menu"
                  else search (Some child) others
              | Some _ -> search found others
              | None -> Error unread)
         | Error No_answer -> Error Tree.no_answer
         | Ok _ | Error (Gone | Not_offered | Code _) -> Error unread) in
    search None children

  let children element = match Mac.read element [ "AXChildren" ] with
    | Ok [ children ] -> elements children
    | Error No_answer -> Error Tree.no_answer
    | Ok _ | Error (Gone | Not_offered | Code _) -> Error unread

  let menu_of element = Result.bind (children element) menu_in

  (* A separator has no title. An unread item may be a second match. *)
  let title_of = function
    | Text "" | Nothing -> Ok None
    | Text title -> Ok (Some title)
    | Unread | Element _ | Number _ | Flag _ | Many _ | Place _ | Extent _ | Span _ -> Error unread

  let rec entries_among = function
    | [] -> Ok []
    | element :: others ->
      (match Mac.read element attributes with
       | Error No_answer -> Error Tree.no_answer
       | Ok [ title; enabled; mark; key; held; children ] ->
         let* name = title_of title in
         (match name with
          | None -> entries_among others
          | Some title ->
            let* children = elements children in
            let* opens = menu_in children in
            let entry =
              { element; title; enabled = Value.flag enabled;
                marked = Tree.text mark <> ""; shortcut = shortcut (Tree.text key) held; opens } in
            Result.map (List.cons entry) (entries_among others))
       | Ok _ | Error (Gone | Not_offered | Code _) -> Error unread)

  let entries menu = Result.bind (children menu) entries_among

  let bar app =
    let none = "the app shows no menu bar" in
    match Mac.read app [ "AXMenuBar" ] with
    | Ok [ bar ] -> Option.to_result (Value.element bar) ~none
    | Error No_answer -> Error Tree.no_answer
    | Ok _ | Error (Gone | Not_offered | Code _) -> Error none

  let titled title entries =
    match List.filter (fun entry -> String.equal entry.title title) entries with
    | _ :: _ as exact -> exact
    | [] ->
        let wanted = alike title in
        List.filter (fun entry -> String.equal (alike entry.title) wanted) entries

  let enabled entry =
    match entry.enabled with
    | Some true -> Ok ()
    | Some false -> Error (Words.name entry.title ^ " is disabled")
    | None -> Error ("the app did not say whether " ^ Words.name entry.title ^ " is enabled")

  let rec entries_at menu ~above = function
    | [] -> entries menu
    | title :: further ->
      let* { opens; title; _ } = entry_at menu ~above title in
      let* below = Option.to_result opens ~none:(Printf.sprintf "%s opens no menu" (Words.name title)) in
      entries_at below ~above:(Words.name title) further

  and entry_at menu ~above title =
    let* entries = entries menu in
    match titled title entries with
    | [ entry ] -> Ok entry
    | _ :: _ :: _ ->
        Error (Printf.sprintf "more than one item in %s matches %s" above (Words.name title))
    | [] ->
        Error (if entries = [] then Printf.sprintf "%s has no items" above
               else Printf.sprintf "there is no %s in %s, which has %s" (Words.name title) above (titles entries))

  let find menu ~above path =
    let rec down menu ~above = function
      | [] -> Error "the path names no item"
      | [ title ] ->
        let* entry = entry_at menu ~above title in
        let* () = enabled entry in
        (match entry.opens with
         | Some below ->
           let* entries = entries below in
           Error (Printf.sprintf "%s opens a menu: name an item of it, too. It has %s" (Words.name entry.title)
                    (titles entries))
         | None -> Ok entry)
      | title :: further ->
        let* entry = entry_at menu ~above title in
        let* () = enabled entry in
        let title = entry.title in
        let* below = Option.to_result entry.opens ~none:(Printf.sprintf "%s opens no menu" (Words.name title)) in
        down below ~above:(Words.name title) further in
    down menu ~above path

  let with_shortcut menu key =
    let is_it chord = Result.fold (Keys.read chord) ~ok:(Keys.same key) ~error:(Fun.const false) in
    let rec scan parents path available found menu =
      let* () = if List.exists (Mac.same menu) parents then Error unread else Ok () in
      let* items = entries menu in
      let rec visit found = function
        | [] -> Ok found
        | entry :: rest ->
            let route = entry.title :: path in
            let allowed = available && entry.enabled = Some true in
            let* found = match entry.opens with
              | Some below -> scan (menu :: parents) route allowed found below
              | None when Option.fold entry.shortcut ~none:false ~some:is_it ->
                  if allowed && Option.is_none found then Ok (Some (List.rev route, entry))
                  else Error "the shortcut has no unique enabled item"
              | None -> Ok found in
            visit found rest in
      visit found items in
    Result.value (scan [] [] true None menu) ~default:None
end
