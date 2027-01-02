open Mac_apps.Mac_port
open Result.Syntax

type mark = Disabled | Enablement_unknown | Focused | Selected
type told = { called : string; name : string; value : string; turns : bool; marks : mark list; row : string }

type 'element item = {
  element : 'element;
  role : string;
  told : told;
  place : frame option;
  hides : bool;
  depth : int;
}

type cut_short = Too_many | Unanswered
type 'element seen = { items : 'element item list; beyond : int; has_a_page : bool; cut : cut_short option }

let why_cut_short = function
  | Too_many -> "the app has more elements than were read"
  | Unanswered -> "the app stopped answering before all its elements were read"

(* -- The vocabulary of AXRoleConstants.h. -- *)

(* These hold other elements. Without a name of its own none of them is worth a line. *)
let silent =
  [ "AXGroup"; "AXScrollArea"; "AXSplitGroup"; "AXSplitter"; "AXLayoutArea"; "AXLayoutItem"; "AXCell"; "AXImage";
    "AXMatte"; "AXRuler"; "AXHandle"; "AXRadioGroup"; "AXUnknown"; "" ]

(* The text in one of these is its name. *)
let named_by_text =
  [ "AXRow"; "AXButton"; "AXMenuButton"; "AXPopUpButton"; "AXRadioButton"; "AXCheckBox"; "AXLink"; "AXHeading";
    "AXMenuItem"; "AXMenuBarItem" ]

let on_and_off = [ "AXCheckBox"; "AXRadioButton"; "AXDisclosureTriangle" ]

(* The same press turns these on and off again. *)
let turned = [ "AXCheckBox"; "AXDisclosureTriangle" ]

(* What is typed goes into one of these. *)
let text_field = "AXTextField"
let text_area = "AXTextArea"
let combo_box = "AXComboBox"
let fields = [ text_field; text_area; combo_box ]

(* These have the keyboard as a whole, and a press on something in them chooses it. *)
let choosers = [ "AXList"; "AXOutline"; "AXTable"; "AXBrowser"; "AXGrid" ]

let row = "AXRow"
let cell = "AXCell"

(* These lie on top of the window, and can be larger than the part that they belong to. *)
let window = "AXWindow"
let menu = "AXMenu"
let sheet = "AXSheet"
let on_top = [ sheet; "AXPopover"; "AXDrawer"; menu ]

(* A subrole. The app tells how many letters are in it, and not which. *)
let secret = "AXSecureTextField"

let web_area = "AXWebArea"
let scroll_area = "AXScrollArea"
let scroll_bar = "AXScrollBar"
let static_text = "AXStaticText"
let slider = "AXSlider"
let knob = "AXValueIndicator"
let only_drawn = [ static_text; "AXImage" ]

(* A column repeats the cells of the rows, and the parts of a scroll bar say nothing that it does not. *)
let not_opened = [ "AXColumn"; "AXGrowArea"; scroll_bar ]

(* "AXPopUpButton" is a pop up button. *)
let words role =
  let bare = if String.starts_with ~prefix:"AX" role then String.sub role 2 (String.length role - 2) else role in
  let said = Buffer.create 24 in
  String.iteri (fun at letter ->
      let follows_small = at > 0 && Char.lowercase_ascii bare.[at - 1] = bare.[at - 1] in
      if follows_small && Char.uppercase_ascii letter = letter && Char.lowercase_ascii letter <> letter then
        Buffer.add_char said ' ';
      Buffer.add_char said (Char.lowercase_ascii letter)) bare;
  Buffer.contents said

(* -- Frames. -- *)

let cut (within : frame) (it : frame) =
  let left = Float.max within.left it.left and top = Float.max within.top it.top in
  let right = Float.min (within.left +. within.wide) (it.left +. it.wide)
  and bottom = Float.min (within.top +. within.high) (it.top +. it.high) in
  if right > left && bottom > top then Some { left; top; wide = right -. left; high = bottom -. top } else None

(* Where Chromium has something out of view, it says that it is at the edge, and one point wide or high. *)
let is_pushed_to_the_edge ({ wide; high; _ } : frame) =
  let is_thin side = side > 0. && side <= 1. in
  is_thin wide <> is_thin high

let in_view within it = if is_pushed_to_the_edge it then None else cut within it

let middle ({ left; top; wide; high } : frame) = { x = left +. (wide /. 2.); y = top +. (high /. 2.) }

let holds ({ left; top; wide; high } : frame) (spot : point) =
  spot.x >= left && spot.y >= top && spot.x < left +. wide && spot.y < top +. high

(* -- Values. -- *)

(* A whole number stays as it is, however large. *)
let number it = if Float.is_integer it && Float.abs it < 1e15 then Printf.sprintf "%.0f" it else Printf.sprintf "%g" it

let is_text (item : _ item) = item.role = static_text
let is_field (item : _ item) = List.mem item.role fields

(* macOS has a sign of its own for a letter that it hides, and other apps have a dot. *)
let dots text =
  let dot letter = if Char.code letter land 0xC0 = 0x80 then "" else "•" in
  String.concat "" (List.map dot (List.of_seq (String.to_seq text)))

let is_the_same was { told = now; _ } =
  String.equal was.called now.called && String.equal was.name now.name && String.equal was.row now.row
  && (String.equal was.value now.value || not now.turns)

let holds_the_same (was : told) { told = now; _ } = was.name <> "" || String.equal was.value now.value

(* https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebCore/accessibility/AccessibilityRenderObject.cpp
   looks for the first text that is drawn in the field, and that is the hint while it is there. *)
let is_a_hint ~hint ~chosen value = String.equal (String.trim value) hint && chosen = Some (0, 0)

let pages items =
  List.filter_map (fun ({ role; element; _ } : _ item) -> if role = web_area then Some element else None) items

(* What lies on top of the window comes last, wherever its app lists it. *)
let from_the_back items =
  let rec split top = function
    | [] -> [], []
    | ({ role; depth; _ } as item) :: more ->
      let top = match top with
        | Some over when depth > over -> top
        | Some _ | None -> if List.mem role on_top then Some depth else None in
      let below, above = split top more in
      if Option.is_none top then item :: below, above else below, item :: above in
  let below, above = split None items in
  below @ above

let first_said texts = Option.value (List.find_opt (fun text -> text <> "") texts) ~default:""
let text value = Option.fold (Value.text value) ~none:"" ~some:String.trim

let no_answer = "the app does not answer: it is busy, or it waits for a dialog"

(* An app can hold more elements than anyone reads. *)
let most_read = 5_000

(* A longer text is read where it is in view. *)
let longest_whole = 4_000

module Make (Mac : S) = struct
  type node = {
    role : string;
    subrole : string;
    title : string;
    description : string;
    placeholder : string;
    help : string;
    value : Mac.element value;
    in_view : (int * int) option;  (* from this character of the value, so many *)
    frame : frame option;
    enabled : bool option;
    selected : bool option;
    label : Mac.element option;
    inside : Mac.element list;
  }

  let attributes =
    [ "AXRole"; "AXSubrole"; "AXTitle"; "AXDescription"; "AXPlaceholderValue"; "AXHelp"; "AXValue";
      "AXVisibleCharacterRange"; "AXPosition"; "AXSize"; "AXEnabled"; "AXSelected"; "AXTitleUIElement"; "AXHeader";
      "AXVisibleRows"; "AXVisibleChildren"; "AXChildren" ]

  let node element =
    let+ values = Mac.read element attributes in
    let read = List.of_seq (Seq.zip (List.to_seq attributes) (List.to_seq values)) in
    let get name = Option.value (List.assoc_opt name read) ~default:Nothing in
    let role = text (get "AXRole") in
    (* A list can have thousands of rows, and only those in view have a place. *)
    let inside = match Value.elements (get "AXVisibleRows"), Value.elements (get "AXVisibleChildren") with
      | (_ :: _ as rows), _ -> Option.to_list (Value.element (get "AXHeader")) @ rows
      | [], (_ :: _ as shown) when role = "AXList" -> shown
      | [], _ -> Value.elements (get "AXChildren") in
    { role; subrole = text (get "AXSubrole"); title = text (get "AXTitle"); description = text (get "AXDescription");
      placeholder = text (get "AXPlaceholderValue"); help = text (get "AXHelp"); value = get "AXValue";
      in_view = Value.span (get "AXVisibleCharacterRange");
      frame = Value.frame ~place:(get "AXPosition") ~extent:(get "AXSize");
      enabled = Value.flag (get "AXEnabled"); selected = Value.flag (get "AXSelected");
      label = Value.element (get "AXTitleUIElement");
      inside = if List.mem role not_opened then [] else inside }

  let name_of node =
    let label () = match Option.map (fun label -> Mac.read label [ "AXValue"; "AXTitle" ]) node.label with
      | Some (Ok values) -> first_said (List.map text values)
      | Some (Error _) | None -> "" in
    if node.role = static_text then first_said [ text node.value; node.title; node.description ]
    else if node.role = scroll_bar then
      match node.frame with Some { wide; high; _ } when wide > high -> "horizontal" | Some _ | None -> "vertical"
    else match first_said [ node.title; node.description ] with
      | "" -> (match label () with "" -> first_said [ node.placeholder; node.help ] | label -> label)
      | name -> name

  let value_of element node = match node.value with
    | Text _ when node.role = static_text -> ""
    | Text whole when node.subrole = secret ->
      let chosen = Value.only Value.span (Mac.read element [ "AXSelectedTextRange" ]) in
      if is_a_hint ~hint:node.placeholder ~chosen whole then "" else dots whole
    | Text whole ->
      (match node.in_view with
       | Some (from, length) when String.length whole > longest_whole && length > 0 ->
         Result.value (Mac.text_in element ~from ~length) ~default:whole
       | Some _ | None -> whole)
    | Number number when List.mem node.role on_and_off ->
      if number = 0. then "off" else if number = 1. then "on" else "mixed"
    | Number number when node.role = scroll_bar -> Printf.sprintf "%.0f%%" (number *. 100.)
    | Number it -> number it
    | Flag it -> if it then "on" else "off"
    | Nothing | Unread | Element _ | Many _ | Place _ | Extent _ | Span _ -> ""

  (* An app can say of every row that it has the focus, and names one element when it is asked itself. *)
  let focused pid = Value.only Value.element (Mac.read (Mac.app pid) [ "AXFocusedUIElement" ])

  let hides element = match Mac.read element [ "AXSubrole" ] with
    | Ok [ subrole ] -> text subrole = secret
    | Ok _ | Error _ -> false

  let marks_of ~has_focus node =
    (* A static label describes the place to point at. It is not itself
       the control, and a window need not report AXEnabled. *)
    let availability =
      match node.enabled with
      | Some true -> []
      | (Some false | None) when node.role = static_text -> []
      | Some false -> [ Disabled ]
      | None when node.role = window -> []
      | None -> [ Enablement_unknown ] in
    let focus = if has_focus then [ Focused ] else [] in
    let selection = match node.selected with Some true -> [ Selected ] | Some false | None -> [] in
    availability @ focus @ selection

  let called_of node = words (if List.mem node.subrole [ ""; "AXUnknown" ] then node.role else node.subrole)

  (* -- What is in view. -- *)

  type walk =
    { mutable left : int; mutable beyond : int; mutable has_a_page : bool; mutable stuck : bool;
      focus : Mac.element option; every : bool }

  let has_focus walk element = Option.fold walk.focus ~none:false ~some:(Mac.same element)

  let in_row name (item : Mac.element item) =
    if item.told.row = "" then { item with told = { item.told with row = name } } else item

  (* [whole]: with everything that is in it. *)
  let rec under walk ~whole ~within ~depth element =
    if walk.left = 0 || walk.stuck then []
    else begin
      walk.left <- walk.left - 1;
      match node element with
      | Error No_answer -> walk.stuck <- true; []
      (* It went while the others were read. *)
      | Error (Gone | Not_offered | Code _) -> []
      | Ok node ->
        let within = if List.mem node.role on_top then Option.value node.frame ~default:within else within in
        let place = Option.bind node.frame (in_view within) in
        match node.frame with
        | Some ({ wide; high; _ } as frame)
          when wide > 0. && high > 0. && Option.is_none place && not (has_focus walk element) ->
          let is_pushed = is_pushed_to_the_edge frame in
          if not (is_pushed && List.mem node.role silent) then walk.beyond <- walk.beyond + 1;
          (* A dialog of a page can be in view and lie in a part of the page that is not. *)
          if is_pushed && whole then List.concat_map (under walk ~whole ~within ~depth) node.inside else []
        | Some _ | None -> listed walk ~whole ~within ~depth ~place element node
    end

  and listed walk ~whole ~within ~depth ~place element node =
    let within = match place with Some place when node.role = scroll_area -> place | Some _ | None -> within in
    let has_focus = has_focus walk element in
    let name = name_of node and value = value_of element node in
    let by_text = name = "" && List.mem node.role named_by_text in
    let worth_a_line =
      walk.every
      || if node.role = scroll_bar then node.enabled <> Some false && value <> ""
      (* Without a name and without a place there is nothing to know of it. *)
      else name <> "" || value <> "" || has_focus || (Option.is_some place && not (List.mem node.role silent)) in
    (* The text that names a row is in a cell of it, and can be deeper. *)
    let whole = whole || by_text in
    let beyond = walk.beyond in
    let inside =
      if whole then
        let depth = if worth_a_line || by_text then depth + 1 else depth in
        List.concat_map (under walk ~whole ~within ~depth) node.inside
      else [] in
    (* A page is empty until its app has gone through it. *)
    if node.role = web_area && (walk.beyond > beyond || not (List.is_empty inside)) then walk.has_a_page <- true;
    (* What the name says already needs no line of its own. *)
    let name, inside =
      if by_text then
        match List.partition (fun (item : Mac.element item) -> item.role = cell) inside with
        (* The one cell of a row is the same place, and some apps name that. *)
        | [ { told = { name; value = ""; _ }; _ } ], others when node.role = row && name <> "" -> name, others
        | _, _ ->
          let texts, others = List.partition is_text inside in
          String.concat " · " (List.map (fun item -> item.told.name) texts), others
      else name, List.filter (fun item -> not (is_text item && item.told.name = name)) inside in
    let inside = if node.role = row then List.map (in_row name) inside else inside in
    if worth_a_line || (by_text && name <> "") then
      { element; role = node.role; place; hides = node.subrole = secret; depth;
        told = { called = called_of node; name; value = (if value = name then "" else value);
                 turns = List.mem node.role turned; marks = marks_of ~has_focus node; row = "" } } :: inside
    else inside

  let walked ?(every = false) ~focus read =
    let walk = { left = most_read; beyond = 0; has_a_page = false; stuck = false; focus; every } in
    let items = read walk in
    if walk.stuck && items = [] then Error no_answer
    else
      let cut = if walk.stuck then Some Unanswered else if walk.left = 0 then Some Too_many else None in
      Ok { items; beyond = walk.beyond; has_a_page = walk.has_a_page; cut }

  let in_window ?every (window : window) element =
    match node element with
    | Error No_answer -> Error no_answer
    | Error (Gone | Not_offered | Code _) -> Error "the window has closed"
    | Ok node ->
      walked ?every ~focus:(focused window.pid) (fun walk ->
          List.concat_map (under walk ~whole:true ~within:window.frame ~depth:0) node.inside)

  (* -- One element. -- *)

  let parent element = Value.only Value.element (Mac.read element [ "AXParent" ])

  (* No app nests its elements deeper. One that did would name itself its parent. *)
  let deepest = 100

  (* What is in it is out of view, as in an area that is itself scrolled out of another one. *)
  let nowhere = { left = 0.; top = 0.; wide = 0.; high = 0. }

  let rec around ~left element =
    if left = 0 then None
    else match Mac.read element [ "AXRole"; "AXPosition"; "AXSize"; "AXParent" ] with
      | Ok [ role; place; extent; parent ] ->
        let role = text role and frame = Value.frame ~place ~extent in
        if role = window || List.mem role on_top then frame
        else
          let further = Option.bind (Value.element parent) (around ~left:(left - 1)) in
          (match frame, further with
           | Some frame, Some further when role = scroll_area ->
             Some (Option.value (cut further frame) ~default:nowhere)
           | (Some _ | None), _ -> further)
      | Ok _ | Error _ -> None

  let everywhere = { left = -1e9; top = -1e9; wide = 2e9; high = 2e9 }

  let from ~whole ~focus element =
    let within = Option.value (Option.bind (parent element) (around ~left:deepest)) ~default:everywhere in
    walked ~focus (fun walk ->
        match node element with
        | Error No_answer -> walk.stuck <- true; []
        | Error (Gone | Not_offered | Code _) -> []
        | Ok node ->
          let place = Option.bind node.frame (in_view within) in
          (* A line of its own, whatever it is: it was asked for. *)
          match listed walk ~whole ~within ~depth:0 ~place element node with
          | item :: _ as items when Mac.same item.element element -> items
          | items ->
            { element; role = node.role; place; hides = node.subrole = secret; depth = 0;
              told = { called = called_of node; name = ""; value = ""; turns = List.mem node.role turned;
                       marks = marks_of ~has_focus:false node; row = "" } } :: items)

  let gone = "it is no longer there"

  let alone element =
    let* seen = from ~whole:false ~focus:None element in
    match seen.items with item :: _ -> Ok item | [] -> Error gone

  let row_of element =
    let rec up left above =
      if left = 0 then ""
      else match Mac.read above [ "AXRole"; "AXParent" ] with
        | Ok [ role; _ ] when text role = row ->
          Result.fold (alone above) ~ok:(fun (item : Mac.element item) -> item.told.name) ~error:(Fun.const "")
        | Ok [ _; further ] -> Option.fold (Value.element further) ~none:"" ~some:(up (left - 1))
        | Ok _ | Error _ -> "" in
    Option.fold (parent element) ~none:"" ~some:(up deepest)

  let whole ~pid element =
    let* seen = from ~whole:true ~focus:(focused pid) element in
    if seen.items = [] then Error gone
    else Ok { seen with items = List.map (in_row (row_of element)) seen.items }

  (* What an app names under a place is often the text of a button and not the button. *)
  let most_up = 4

  let is_at element spot =
    match Mac.read element [ "AXPosition"; "AXSize" ] with
    | Ok [ place; extent ] ->
      Option.fold (Value.frame ~place ~extent) ~none:false ~some:(fun frame -> holds frame spot)
    | Ok _ | Error _ -> false

  let nearest is_it element =
    let rec up left element = match alone element with
      | Ok item when is_it item -> Some item
      | Ok _ | Error _ -> if left = 0 then None else Option.bind (parent element) (up (left - 1)) in
    up most_up element

  let named element = match nearest (fun (item : Mac.element item) -> item.told.name <> "") element with
    | Some _ as found -> found
    | None -> Result.to_option (alone element)

  (* A press on the text in a field is one on the field. *)
  let field_at element =
    let rec up left element = match Mac.read element [ "AXRole"; "AXParent" ] with
      | Ok [ role; _ ] when List.mem (text role) fields -> Some element
      | Ok [ role; parent ] when left > 0 && List.mem (text role) (static_text :: silent) ->
        Option.bind (Value.element parent) (up (left - 1))
      | Ok _ | Error _ -> None in
    up most_up element

  let is_in element around =
    let rec up left element =
      Mac.same element around
      || (left > 0 && Option.fold (parent element) ~none:false ~some:(up (left - 1))) in
    up most_up element

  let is_apart one other =
    let rec way_out left element =
      if left = 0 then None
      else match Mac.read element [ "AXRole"; "AXParent" ] with
        | Ok [ role; _ ] when text role = window -> Some [ element ]
        | Ok [ _; parent ] ->
          Option.map (List.cons element) (Option.bind (Value.element parent) (way_out (left - 1)))
        | Ok _ | Error _ -> None in
    let passes way element = List.exists (Mac.same element) way in
    match way_out deepest one, way_out deepest other with
    | Some from_one, Some from_other -> not (passes from_one other || passes from_other one)
    | (Some _ | None), _ -> false

  let is_chosen_from element field = match Mac.read element [ "AXRole" ] with
    | Ok [ role ] -> List.mem (text role) choosers && is_in field element
    | Ok _ | Error _ -> false

  (* Itself, or the first of these that it is in. *)
  let first_of roles element =
    let rec up left element =
      if left = 0 then None
      else match Mac.read element [ "AXRole"; "AXParent" ] with
        | Ok [ role; _ ] when List.mem (text role) roles -> Some element
        | Ok [ _; parent ] -> Option.bind (Value.element parent) (up (left - 1))
        | Ok _ | Error _ -> None in
    up deepest element

  let page_around element = first_of [ web_area ] element
  let is_in_a_page element = Option.is_some (page_around element)

  (* A frame in a text is a page of its own, and a combo box is only what its field is in. *)
  let text_around element =
    let is_a_text around = match Mac.read around [ "AXRole" ] with
      | Ok [ role ] -> text role <> web_area
      | Ok _ | Error _ -> false in
    match Option.bind (parent element) (first_of [ text_field; text_area; web_area ]) with
    | Some around when is_a_text around -> Some around
    | Some _ | None -> None

  let is_a_part_of element text =
    let rec up left part = match text_around part with
      | Some around -> Mac.same around text || (left > 0 && up (left - 1) around)
      | None -> false in
    up most_up element

  (* A page knows exactly what is at a place. Other apps tell of what they draw over something else, too, and a press
     goes through that: Chrome has a group without a name over its tabs, and Safari shows an address as a text over the
     field for it. *)
  let in_the_way_of element there =
    let is_in_a_page = lazy (is_in_a_page element) in
    let takes_a_press (item : Mac.element item) =
      let is_drawn = List.mem item.role only_drawn in
      (item.told.name <> "" && (not is_drawn || Lazy.force is_in_a_page))
      || not (is_drawn || List.mem item.role silent)
      || Result.fold (Mac.actions item.element) ~ok:(List.mem "AXPress") ~error:(Fun.const false) in
    match nearest takes_a_press there with
    | Some over when is_apart over.element element -> Some over
    | Some _ | None -> None

  (* -- A text that goes along when a page scrolls. -- *)

  (* So many elements are looked at for it. *)
  let farthest_text = 200

  (* An app tells of whole points, so one and a bit can be two. *)
  let a_point = 2.

  let text_near element =
    let left = ref farthest_text in
    let rec first_in element =
      decr left;
      if !left < 0 then None
      else match Mac.read element [ "AXRole"; "AXValue"; "AXChildren" ] with
        | Ok [ role; value; _ ] when text role = static_text && text value <> "" -> Some element
        | Ok [ _; _; inside ] -> List.find_map first_in (Value.elements inside)
        | Ok _ | Error _ -> None in
    let rec around element = match first_in element with
      | Some _ as found -> found
      | None ->
        match Mac.read element [ "AXRole"; "AXParent" ] with
        | Ok [ role; parent ] when !left > 0 && text role <> web_area -> Option.bind (Value.element parent) around
        | Ok _ | Error _ -> None in
    around element

  let goes_by_a_point element =
    let place () = Result.to_option (Mac.place_of_text element ~from:0 ~length:1) in
    let has_gone (before : frame) (now : frame) =
      let far = Float.max (Float.abs (now.left -. before.left)) (Float.abs (now.top -. before.top)) in
      far > 0. && far <= a_point in
    Option.map (fun before () -> Option.fold (place ()) ~none:false ~some:(has_gone before)) (place ())

  let window_itself element = first_of [ window ] element

  (* macOS gives it all that is typed for the window that it hangs on, or for another sheet there. *)
  let is_below_a_sheet ~pid element =
    let says it name kind = Value.only kind (Mac.read it [ name ]) in
    match says (Mac.app pid) "AXFocusedWindow" Value.element with
    | Some used when says used "AXRole" Value.text = Some sheet ->
      let hangs_on part = is_in used part && not (Mac.same used part) in
      Option.fold (first_of [ window; sheet ] element) ~none:false ~some:hangs_on
    | Some _ | None -> false

  let window_around element = Option.bind (window_itself element) Mac.window_of
  let belongs element ~window = window_around element = Some window
end
