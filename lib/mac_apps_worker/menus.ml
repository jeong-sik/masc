open Mac_apps.Mac_port
open Result.Syntax

type shortcut =
  | No_shortcut
  | Chord of string
  | With_fn of string
  | Unknown of string option

type 'element entry = {
  element : 'element;
  title : string;
  enabled : bool option;
  marked : bool;
  shortcut : shortcut;
  primary : 'element option;
  opens : 'element option;
}

(* AXAttributeConstants.h: the bits of AXMenuItemCmdModifiers. *)
let with_shift = 1
let with_option = 2
let with_control = 4
let without_command = 8

(* The Globe (fn) bit is also reported by AppKit, for example in
   Emoji & Symbols (0x18). Keys cannot request a Globe shortcut. *)
let with_fn = 0x10

let chord key bits =
  let known = with_shift lor with_option lor with_control lor without_command lor with_fn in
  match Value.number bits with
  | Some bits when Float.is_integer bits && bits >= 0. && bits <= Float.of_int known ->
    let held = Float.to_int bits in
    let bit mask name = if held land mask = 0 then "" else name ^ "+" in
    let chord =
      bit with_control "Control" ^ bit with_option "Alt" ^ bit with_shift "Shift"
      ^ (if held land without_command = 0 then "Meta+" else "") ^ key in
    if held land with_fn <> 0 then With_fn chord
    else if Result.is_ok (Keys.read chord) then Chord chord
    else Unknown (Some key)
  | None | Some _ -> Unknown (Some key)

let shortcut_words = function
  | No_shortcut -> ""
  | Chord chord -> ", " ^ chord
  | With_fn chord -> ", fn+" ^ chord
  | Unknown _ -> ", shortcut unknown"

(* People write three dots where a title has one sign, and do not mind capitals. *)
let alike title =
  String.lowercase_ascii (String_util.replace_substring ~needle:"…" ~by:"..." (String.trim title))

let line entry =
  Words.name entry.title
  ^ (if Option.is_some entry.opens then " >" else "")
  ^ shortcut_words entry.shortcut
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
    [ "AXTitle"; "AXEnabled"; "AXMenuItemMarkChar"; "AXMenuItemCmdChar"; "AXMenuItemCmdModifiers"; "AXChildren";
      "AXMenuItemPrimaryUIElement" ]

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

  (* A bulk read can omit an attribute even when a single read supplies
     it. Only a single read confirming no value takes AppKit's default
     Command modifier. A failed read is never a default. *)
  let shortcut element key held =
    match key with
    | Text "" | Nothing -> No_shortcut
    | Text key ->
        (match held with
         | Nothing ->
             (match Mac.read element [ "AXMenuItemCmdModifiers" ] with
              | Ok [ value ] ->
                  (match value with
                   | Nothing -> chord key (Number 0.)
                   | Number _ | Text _ | Unread | Flag _ | Element _ | Many _ | Place _ | Extent _ | Span _ ->
                       chord key value)
              | Ok _ | Error _ -> Unknown (Some key))
         | Number _ | Text _ | Unread | Flag _ | Element _ | Many _ | Place _ | Extent _ | Span _ ->
             chord key held)
    | Unread | Number _ | Flag _ | Element _ | Many _ | Place _ | Extent _ | Span _ -> Unknown None

  let inspect menu =
    let* items = children menu in
    let rec read seen issue = function
      | [] -> List.rev seen, issue
      | element :: others ->
        (match Mac.read element attributes with
         | Error No_answer -> List.rev seen, Some Tree.no_answer
         | Ok [ title; enabled; mark; key; held; children; primary ] ->
           (match title_of title with
            | Error why -> read seen (Some why) others
            | Ok None -> read seen issue others
            | Ok (Some title) ->
              (match Result.bind (elements children) menu_in with
               | Error why -> List.rev seen, Some why
               | Ok opens ->
                 let primary = match primary with
                   | Nothing -> Some element
                   | Element other -> Some other
                   | Unread | Many _ | Number _ | Text _ | Flag _ | Place _ | Extent _ | Span _ -> None in
                 let entry =
                   { element; title; enabled = Value.flag enabled; marked = Tree.text mark <> "";
                     shortcut = shortcut element key held; primary; opens } in
                 read (entry :: seen) issue others))
         | Ok _ | Error (Gone | Not_offered | Code _) -> read seen (Some unread) others) in
    Ok (read [] None items)

  let entries menu =
    let* items, issue = inspect menu in
    match issue with None -> Ok items | Some why -> Error why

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
    | [] -> inspect menu
    | title :: further ->
      let* { opens; title; _ } = entry_at menu ~above title in
      let* below = Option.to_result opens ~none:(Printf.sprintf "%s opens no menu" (Words.name title)) in
      entries_at below ~above:(Words.name title) further

  and entry_at menu ~above title =
    let* entries = entries menu in
    match titled title entries with
    | [ entry ] -> Ok entry
    | _ :: _ :: _ as candidates ->
        (* Dynamic variants point at their primary via AXMenuItemPrimaryUIElement.
           A shared title or shortcut alone never establishes this relation. *)
        let primary item =
          List.for_all
            (fun other -> Option.fold other.primary ~none:false ~some:(Mac.same item.element))
            candidates in
        (match List.filter primary candidates with
         | [ item ] -> Ok item
         | [] | _ :: _ :: _ ->
             let show row = Words.name row.title ^ shortcut_words row.shortcut in
             let shown = List.map show (List.take most_named candidates) in
             Error (Printf.sprintf "more than one item in %s matches %s: %s"
                      above (Words.name title) (String.concat " / " shown)))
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

  type availability = Enabled | Disabled_at of Mac.element | Unconfirmed

  type match_so_far =
    | Missing
    | Disabled of (Mac.element * Mac.element * string list) list
    | Found of string list * Mac.element entry

  let with_shortcut ?wait_until menu (key : Keys.t) =
    let is_it chord = Result.fold (Keys.read chord) ~ok:(Keys.same key) ~error:(Fun.const false) in
    let same_key letter =
      match Keys.read letter with
      | Ok other -> other.code = key.code
      | Error _ -> false in
    let available parent item =
      match parent, item.enabled with
      | Disabled_at _, _ -> parent
      | (Enabled | Unconfirmed), Some false -> Disabled_at item.element
      | Enabled, Some true -> Enabled
      | Unconfirmed, (None | Some true) | Enabled, None -> Unconfirmed in
    let command found allowed route entry =
      match entry.shortcut with
      | Unknown letter when Option.fold letter ~none:true ~some:same_key ->
          Error ("the shortcut of " ^ Words.name entry.title ^ " is unknown")
      | Chord chord when is_it chord ->
          (match allowed, found with
           | Enabled, (Missing | Disabled _) -> Ok (Found (List.rev route, entry))
           | Disabled_at at, Missing -> Ok (Disabled [ entry.element, at, route ])
           | Disabled_at at, Disabled earlier -> Ok (Disabled ((entry.element, at, route) :: earlier))
           | Disabled_at _, Found _ -> Ok found
           | Unconfirmed, _ -> Error ("the availability of " ^ Words.name entry.title ^ " is unknown")
           | Enabled, Found _ -> Error "more than one enabled item shows the shortcut")
      | No_shortcut | With_fn _ | Unknown _ | Chord _ -> Ok found in
    let rec scan parents path parent found menu =
      let* () = if List.exists (Mac.same menu) parents then Error unread else Ok () in
      let* items = entries menu in
      let rec visit found = function
        | [] -> Ok found
        | entry :: rest ->
            let route = entry.title :: path in
            let allowed = available parent entry in
            let* found = match entry.opens with
              | Some below -> scan (menu :: parents) route allowed found below
              | None -> command found allowed route entry in
            visit found rest in
      visit found items in
    let resolve () = scan [] [] Enabled Missing menu in
    let* found = resolve () in
    match found with
    | Missing -> Ok None
    | Found (path, entry) -> Ok (Some (path, entry))
    | Disabled pending ->
        (* Command has just gone down. Wait on AXEnabled alone, then
           verify the shortcut and the identity of the command once. *)
        let changed (_, at, _) =
          match Mac.read at [ "AXEnabled" ] with
          | Ok [ value ] -> Value.flag value <> Some false
          | Ok _ | Error _ -> true in
        let disabled = Error "the shortcut is disabled" in
        if Option.fold wait_until ~none:false ~some:(fun wait ->
            wait (fun () -> List.exists changed pending)) then
          let* again = resolve () in
          (match again with
           | Found (path, entry) when
               List.exists (fun (old, _, route) ->
                   Mac.same old entry.element && List.equal String.equal (List.rev route) path) pending ->
               Ok (Some (path, entry))
           | Found _ | Missing -> Error "the shortcut changed while the menu was updating"
           | Disabled _ -> disabled)
        else disabled
end
