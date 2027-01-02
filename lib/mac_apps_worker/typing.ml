open Mac_apps.Mac_port
open Result.Syntax

let between_keys = 0.003

(* A page takes a text a moment after it has said so. *)
let longest_for_a_text_to_show = 3.
let longest_for_a_line_to_show = 1.

(* What a reader sees as one letter goes into one key, however many characters make it up. *)
let letters text = List.rev (Uuseg_string.fold_utf_8 `Grapheme_cluster (fun letters letter -> letter :: letters) [] text)

let has_a_key_of_its_own letter = Char.code letter < 0x20

type stroke = Press of Keys.t | Break of { behind : int }  (* so many letters of its line *)

(* What a person presses for it. Where people chat, Enter alone sends the message. *)
let strokes_for text ~in_lines =
  let typed line = List.map (fun letter -> Press (Keys.typed letter)) (letters line) in
  let rec by_line = function
    | [] -> []
    | [ line ] -> typed line
    | line :: more -> let keys = typed line in keys @ (Break { behind = List.length keys } :: by_line more) in
  match String.split_on_char '\n' text with
  | lines when List.exists (String.exists has_a_key_of_its_own) lines -> None
  | _ :: _ :: _ when not in_lines -> None
  | lines -> Some (by_line lines)

(* A page has a line break of its own behind the last line of a rich text, and letters that nobody sees in an empty one. *)
let invisible = [ "\n"; "\u{200B}"; "\u{FEFF}" ]
let visible text = List.filter (fun letter -> not (List.mem letter invisible)) (letters text)
let how_many text = List.length (visible text)
let is_blank text = how_many text = 0

(* A browser shows so many dots for a text that it hides. *)
let dots_for text = Page_insertion.units (String.concat "" (visible text))

let unsure = "the app stopped answering while it took the text: look at what it holds"

(* What an app answers about the value of a field. Some tell of none where it is empty. A field that could not be read
   can hold anything. *)
type answer = Says of string | Has_none | Unsaid

let in_words = function
  | Text now -> Says now
  | Number now -> Says (Tree.number now)
  | Nothing -> Has_none
  | Unread | Flag _ | Element _ | Many _ | Place _ | Extent _ | Span _ -> Unsaid

module Make (Mac : S) = struct
  module Tree_of = Tree.Make (Mac)
  module Aim_of = Aim.Make (Mac)
  module Hand_of = Hand.Make (Mac)
  module Pages_of = Pages.Make (Mac)
  module Desk_of = Desk.Make (Mac)

  type keyboard = {
    window : window;  (* a key goes to this one *)
    field : Mac.element option;  (* and there to this, if the app says so *)
    doubt : Doubt.t option;
  }

  (* A field that was just pressed has it when the app does not say what does. *)
  let keyboard ?pressed (run : Aim_of.t) =
    let* () = Aim_of.still_in_front run in
    let* window = Aim_of.current run in
    let doubt = Aim_of.attend run (Aim_of.takes_keys run window) in
    let is_in_it element = Tree_of.belongs element ~window:run.window in
    let into field = { window = Aim_of.own_window field ~otherwise:window; field = Some field; doubt } in
    match Aim_of.focused run, pressed with
    | Some field, _ when is_in_it field -> Ok (into field)
    | Some _, _ -> Error "another window of the app has the keyboard: click in this one, where the keys are to go"
    | None, Some field when is_in_it field -> Ok (into field)
    | None, (Some _ | None) -> Ok { window; field = None; doubt }

  (* How a text goes in depends on the field, and the app can say a moment later than the field that it is the one. *)
  let keyboard_for_a_text ?pressed run =
    let is_known () = Option.is_some pressed || Option.is_some (Aim_of.focused run) in
    let (_ : bool) = Aim_of.until run ~most:Hand.longest_for_the_caret is_known in
    keyboard ?pressed run

  let key_that_writes keys text ~with_command =
    let find written = List.find_index (fun key -> String.equal (written key) text) keys in
    let under_command () = find (fun { with_command; alone = _ } -> with_command) in
    if with_command then under_command ()
    else match find (fun { alone; with_command = _ } -> alone) with
      | Some _ as code -> code
      | None -> under_command ()

  (* A guess could press another shortcut, and what is typed says itself what it writes. *)
  let on_this_keyboard keys { Keys.code; text; modifiers; elsewhere } =
    let find (wanted, held) =
      Option.map (fun code -> code, held) (key_that_writes keys wanted ~with_command:(List.mem Command held)) in
    match List.find_map find elsewhere with
    | Some found -> Ok found
    | None when elsewhere = [] || text <> "" -> Ok (code, modifiers)
    | None ->
      Error ((if keys = [] then "macOS does not say which key of this Mac writes this"
              else "the keyboard of this Mac has no key that writes this by itself") ^ ": choose the menu item for it")

  let tap (run : Aim_of.t) window keys key =
    let* code, modifiers = on_this_keyboard keys key in
    let send pressed = Mac.key (Aim_of.towards run window) ~code ~text:key.Keys.text ~pressed modifiers in
    let is_sent = Ending.movement run.ending (fun () -> let down = send true in send false && down) in
    run.clock.sleep between_keys;
    if is_sent then Ok () else Error "macOS does not send this key"

  (* Describe partial progress without counting the characters of a hidden field. *)
  let one_by_one ~what them tap =
    let all = List.length them in
    let rec from so_far = function
      | [] -> Ok ()
      | next :: more ->
        (match tap next with
         | Ok () -> from (so_far + 1) more
         | Error _ as refused when so_far = 0 -> refused
         | Error why ->
           match what with
           | None -> Error (why ^ ". Part of the hidden text may have gone in before that")
           | Some unit_name -> Error (Printf.sprintf "%s. %d of the %d %s went in before that" why so_far all unit_name)) in
    from 0 them

  type took =
    | Took of Doubt.t option
    | Shows_nothing  (* The app says that it has taken it. *)
    | Did_not_take
    | Broke_off of string  (* and why. Some of it can be there *)

  let character_count value =
    match Value.number value with
    | Some n when Float.is_integer n && n >= 0. && n < Float.of_int max_int -> Some (Float.to_int n)
    | Some _ | None -> None

  let caret element = match Mac.read element [ "AXNumberOfCharacters"; "AXSelectedTextRange" ] with
    | Ok [ characters; chosen ] ->
      (match character_count characters, Value.span chosen with
       | Some characters, Some (from, length) -> Some (characters, from, length)
       | (Some _ | None), _ -> None)
    | Ok _ | Error _ -> None

  let value element = match Mac.read element [ "AXValue" ] with Ok [ value ] -> value | Ok _ | Error _ -> Nothing

  let answer element = match Mac.read element [ "AXValue" ] with
    | Ok [ value ] -> in_words value
    | Ok _ | Error _ -> Unsaid

  let held element = match answer element with Says now -> Some now | Has_none | Unsaid -> None

  (* A field that hides its text still shows its dots, and the range of those that are chosen. *)
  let hidden element = match Mac.read element [ "AXValue"; "AXPlaceholderValue"; "AXSelectedTextRange" ] with
    | Ok [ value; hint; range ] ->
      let chosen = Value.span range in
      (match in_words value with
       | Says now when Tree.is_a_hint ~hint:(Tree.text hint) ~chosen now -> Says "", chosen
       | (Says _ | Has_none | Unsaid) as said -> said, chosen)
    | Ok _ | Error _ -> Unsaid, None

  let password element =
    if not (Tree_of.hides element) then None
    else match hidden element with
      | Says held, Some ((_, chosen) as range) when chosen < how_many held -> Some (held, range)
      | (Says _ | Has_none | Unsaid), (Some _ | None) -> None

  let answer_of (item : Mac.element Tree.item) =
    if item.hides then fst (hidden item.element) else answer item.element

  (* A caret can move before the text arrives. It can disambiguate an
     equal-length replacement, but never override a wrong number of dots. *)
  let has_come_in text ~before:(had, chosen) ~now:(has, caret) =
    let count = dots_for text in
    let dots = function Says now -> Some (how_many now) | Has_none -> Some 0 | Unsaid -> None in
    let fits total (from, length) =
      from >= 0 && length >= 0 && from <= total && length <= total - from in
    let is_behind had ((from, length) as range) =
      fits had range &&
      let expected = had - length + count in
      dots has = Some expected
      && Option.fold caret ~none:true ~some:(fits expected)
      && (count <> length || caret = Some (from + count, 0)) in
    match dots had, chosen with
    | Some had, Some chosen -> is_behind had chosen
    | Some 0, None -> is_behind 0 (0, 0)
    | (Some _ | None), (Some _ | None) -> false

  (* Chromium says that it takes one, and does nothing with it. So does WebKit:
     https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebCore/accessibility/AccessibilityObject.h#L575 *)
  let takes_a_text (run : Aim_of.t) element =
    Mac.may_write element "AXSelectedText" && not (Pages_of.is_of_chromium element || Pages_of.is_of_webkit element)
    && not (Desk_of.gets_keys run.desk element)

  (* On an accepted but unobserved write never send keys in the same run.
     The app could still insert the text later. *)
  let write_selected (run : Aim_of.t) element text accepted =
    match Mac.write element "AXSelectedText" (Text text) with
    | Ok () ->
      (match accepted () with
       | Shows_nothing -> Desk_of.tell_keys run.desk ~pid:run.pid element; Shows_nothing
       | (Took _ | Did_not_take | Broke_off _) as took -> took)
    | Error No_answer -> Broke_off unsure
    | Error (Gone | Not_offered | Code _) -> Did_not_take

  (* For fill and hidden input the caller checks the resulting whole
     value or mask. A change of selection only ends this first wait. *)
  let insert run element text =
    let caret_before = caret element and held_before = held element in
    write_selected run element text @@ fun () ->
    let has_changed before now = Option.is_some before && Option.is_some now && now <> before in
    let has_come () = has_changed caret_before (caret element) || has_changed held_before (held element) in
    if (text = "" && held_before = Some "") || Aim_of.until run ~most:longest_for_a_text_to_show has_come
    then Took None else Shows_nothing

  let called_there element =
    Result.fold (Tree_of.alone element) ~error:Fun.id ~ok:(fun (item : Mac.element Tree.item) -> Words.known item.told)

  let keys_go_to_the_sheet run ~over =
    let in_it = Option.fold (Aim_of.focused run) ~none:"" ~some:(fun now -> ", to " ^ called_there now) in
    "the keys would go to the sheet over " ^ over ^ in_it ^ ": answer the sheet first"

  (* What is typed after a press on a field is meant for this field, and so it is when nobody has read of it. *)
  let find_the_caret (run : Aim_of.t) = match !(run.missing) with
    | None -> Ok (None, None)
    | Some ({ Aim_of.goal = In_field field; before = _ } as caret)
      when Tree_of.is_below_a_sheet ~pid:run.pid field && not (Aim_of.has_moved run caret) ->
      Error (keys_go_to_the_sheet run ~over:(called_there field))
    | Some ({ goal = In_field _ | At_place _; before = _ } as caret) ->
      let is_settled () = Option.is_some (Aim_of.focused run) && not (Aim_of.is_missing run caret) in
      let (_ : bool) = Aim_of.shows_caret run caret ~most:Hand.longest_for_the_caret is_settled in
      (match Aim_of.focused run with
       | Some now when Aim_of.is_missing run caret ->
         Error ("the caret did not come with the last click or fill, and this would go to another place: "
                ^ called_there now)
       | (Some _ | None) as now ->
         run.missing := None;
         let field = match caret.goal with In_field field -> Some field | At_place _ -> None in
         let has_it = Option.fold field ~none:false ~some:(Aim_of.has_the_keyboard run) in
         Ok (if Option.is_some now || has_it then None, None else Some Doubt.Caret_unsaid, field))

  (* Some pages report a paragraph terminator after the last line. An
     extra line break in a native field is a different value. *)
  let is_the_text element wanted now =
    Words.same_text wanted now
    || (Words.same_text (wanted ^ "\n") now && Tree_of.is_in_a_page element)

  let holds (item : Mac.element Tree.item) text = match answer_of item with
    | Says now when item.hides -> how_many now = dots_for text
    | Says now -> is_the_text item.element text now
    | Has_none | Unsaid -> false

  let holds_nothing item = match answer_of item with Says now -> is_blank now | Has_none | Unsaid -> false

  (* What is selected makes way for what is typed. *)
  let letters_that_stay element = match Mac.read element [ "AXValue"; "AXSelectedText" ] with
    | Ok [ value; selected ] ->
      let count value = Option.fold (Value.text value) ~none:0 ~some:how_many in
      count value - count selected
    | Ok _ | Error _ -> 0

  (* The page goes on with a long text after its last key. Something else can move in the field without an end. *)
  let rec gets_there (run : Aim_of.t) element ~most ~left is_there =
    let before = held element in
    let has_moved () = is_there () || held element <> before in
    let may_go_on () = left > 0 && Result.is_ok (run.in_time ()) in
    if may_go_on () && Aim_of.shows run element ~most has_moved && not (is_there ()) then
      gets_there run element ~most ~left:(left - 1) is_there

  (* While an input method is on, Safari gives a key to its page when the method has answered for it. For a line break
     that takes longer than for the letters behind it, and they come first then. A page can make something else of a
     line, as of "- " where a list begins, so every line is counted for itself. *)
  let in_its_turn run element =
    let there = ref (letters_that_stay element) and shows_breaks = ref true in
    fun ~behind press ->
      if !shows_breaks then
        gets_there run element ~most:longest_for_a_line_to_show ~left:behind (fun () ->
            letters_that_stay element = !there + behind);
      let before = held element in
      let+ () = press () in
      let is_in () = held element <> before in
      shows_breaks := !shows_breaks && Aim_of.shows run element ~most:longest_for_a_line_to_show is_in;
      there := letters_that_stay element

  let at_once ~behind:_ press = press ()

  (* Chromium asks the input method itself, and takes the next key when it has the answer. *)
  let breaks_in run element = if Pages_of.is_of_webkit element then in_its_turn run element else at_once

  let type_all (run : Aim_of.t) window ~hides ~break strokes =
    let layout = Mac.keyboard () in
    (* A line break waits for its line first, and somebody can bring up another app in the meantime. *)
    let press key =
      let* () = run.in_time () in
      let* () = Aim_of.still_in_front run in
      tap run window layout key in
    one_by_one strokes ~what:(if hides then None else Some "letters") (function
        | Press key -> press key
        | Break { behind } -> break ~behind (fun () -> press Keys.line_break))

  let parts element = match Mac.read element [ "AXChildren" ] with
    | Ok [ parts ] -> Value.elements parts
    | Ok _ | Error _ -> []

  (* What stands in a rich text are elements of their own. An empty one looks like a plain field. *)
  let is_rich element = not (List.is_empty (parts element))

  (* One that the script of a page moves has no knob of its own, and takes no value. *)
  let is_a_slider_of_webkit (item : Mac.element Tree.item) =
    let is_a_knob part = Value.only Value.text (Mac.read part [ "AXRole" ]) = Some Tree.knob in
    item.role = Tree.slider && Pages_of.is_of_webkit item.element && List.exists is_a_knob (parts item.element)

  (* Tapping the keys does not mean that the page received them. Observe
     the selection before the first stroke and compare the entire result.
     The counts above only pace line breaks in an input method. *)
  let insertion ~page field text =
    match Mac.read field [ "AXValue"; "AXSelectedText"; "AXSelectedTextRange"; "AXChildren" ] with
    | Ok [ value; selected; range; children ] ->
      (* Value.elements also returns [] when the read fails. *)
      let no_children = children = Many [||] in
      Option.map (fun before ->
          before, Page_insertion.expect ~page ~before ~selected:(Value.text selected) ~range:(Value.span range)
            ~no_children ~text) (Value.text value)
    | Ok _ | Error _ -> None

  let shows_insertion field ~allows_paragraph expected now =
    match Page_insertion.compare_value expected now with
    | Match -> true
    | Needs_rich_text -> allows_paragraph && is_rich field
    | Different -> false

  let insert_visible run field ~before ~expected ~allows_paragraph text =
    let shows now = Option.fold expected ~none:false
        ~some:(fun expected -> shows_insertion field ~allows_paragraph expected now) in
    write_selected run field text @@ fun () ->
    let complete () = Option.fold (held field) ~none:false ~some:shows in
    if Aim_of.shows run field ~most:longest_for_a_text_to_show complete then Took None
    else match held field with
      | Some now when shows now -> Took None
      | Some now when not (is_blank now || Words.same_text before now) -> Took (Some (Doubt.Holds now))
      | Some _ | None -> Shows_nothing

  let text run text =
    let* unsaid, pressed = find_the_caret run in
    let* { window; field; doubt } = keyboard_for_a_text ?pressed run in
    let at = Option.bind field (fun field -> Result.to_option (Tree_of.alone field)) in
    let into = Option.fold at ~none:"" ~some:(fun (item : Mac.element Tree.item) -> " into " ^ Words.called item.told) in
    let hides = Option.fold at ~none:false ~some:(fun (item : Mac.element Tree.item) -> item.hides) in
    let many = if hides then "" else Printf.sprintf " %d letters" (List.length (letters text)) in
    let typed = "typed" ^ many ^ into in
    let outcome = Option.bind at (Aim_of.landing run) in
    (* What was chosen in it right before can still be on its way from a page at rest. *)
    let hidden_now field = Pages_of.catch_up run.pages run.clock window [ field ]; hidden field in
    let hidden_before = if hides then Option.map hidden_now field else None in
    let all_letters_show field () =
      Option.fold hidden_before ~none:false ~some:(fun before -> has_come_in text ~before ~now:(hidden field)) in
    let lacks_letters sent =
      sent ^ ", and it does not show as many letters as it should have now. Look at the picture: if all of them are \
              there, go on from there, and if not, press Meta+a and type the whole text again" in
    (* A field that does not tell both what it holds and where its caret is could have the text and not show it. *)
    let is_a_text_area = Option.fold at ~none:false ~some:(fun (item : Mac.element Tree.item) ->
        item.role = Tree.text_area) in
    let as_a_whole field =
      if not (takes_a_text run field) || Option.is_none (caret field) then Did_not_take
      else if hides then (
        if Option.is_none (held field) then Did_not_take
        else match insert run field text with
          | Took _ ->
            if Aim_of.shows run field ~most:longest_for_a_text_to_show (all_letters_show field) then
              Took (Some Doubt.Value_hidden)
            else Broke_off (lacks_letters ("sent the text" ^ into))
          | (Shows_nothing | Did_not_take | Broke_off _) as took -> took)
      else
        let page = Tree_of.is_in_a_page field in
        match insertion ~page field text with
        | None -> Did_not_take
        | Some (before, expected) ->
          insert_visible run field ~before ~expected ~allows_paragraph:(page && is_a_text_area) text in
    match Option.fold field ~none:Did_not_take ~some:as_a_whole with
    | Took doubt ->
      let doubt = if Option.is_none at && Option.is_some doubt then Some Doubt.Value_unsaid else doubt in
      let said = if Option.is_some doubt then "sent the text" ^ into else typed in
      Ok { Aim.said; doubt; outcome }
    | Shows_nothing ->
      Error ("the app says that it took the text" ^ into
             ^ ", and nothing of it shows. Look at the field. If the text is not there, type it again: then it goes in \
                key by key")
    | Broke_off why -> Error why
    | Did_not_take ->
      let in_a_page = match Option.bind field Tree_of.field_at with
        | Some field when Tree_of.is_in_a_page field -> Some field
        | Some _ | None -> None in
      (* A retry after an ignored selection write is still a field we
         can read. A key-only native terminal need not expose its buffer. *)
      let observed = match in_a_page, field with
        | Some field, _ -> Some field
        | None, Some field when Desk_of.gets_keys run.desk field -> Some field
        | None, (Some _ | None) -> None in
      (match strokes_for text ~in_lines:(is_a_text_area && Option.is_some in_a_page) with
       | None ->
         let as_keys = "a line break or a tab is a key of its own there: " in
         Error (if Option.is_some field then
                  "what has the keyboard takes keys and no whole text, and " ^ as_keys
                  ^ "type the parts and press Enter or Tab between them"
                else
                  "the app does not say what has the keyboard, and " ^ as_keys
                  ^ "click the field right before you type, or press Enter or Tab between the parts")
       | Some strokes ->
         let break = Option.fold field ~none:at_once ~some:(breaks_in run) in
         let before = Option.fold observed ~none:Unsaid ~some:answer in
         let stay = Option.fold observed ~none:0 ~some:letters_that_stay in
         let expected = Option.bind observed (fun field ->
             Option.bind (insertion ~page:(Option.is_some in_a_page) field text) snd) in
         let* () = type_all run window strokes ~hides ~break in
         let went_in = Ok { Aim.said = typed ^ ", key by key"; doubt = (if Option.is_some doubt then doubt else unsaid);
                            outcome } in
         let may_rest = Pages_of.may_rest run.pages window in
         let sent = "sent keys" ^ into and at_rest = if may_rest then " (" ^ Pages.at_rest ^ ")" else "" in
         let wait_for field is_there =
           let most = if may_rest || hides then longest_for_a_text_to_show else longest_for_a_line_to_show in
           gets_there run field ~most ~left:(List.length strokes) is_there in
         let after_hidden_keys field =
           wait_for field (all_letters_show field);
           if all_letters_show field () then Ok { Aim.said = sent; doubt = Some Doubt.Value_hidden; outcome }
           else Error (lacks_letters (sent ^ at_rest)) in
         let after_keys field =
           let shows = shows_insertion field ~allows_paragraph:(Option.is_some in_a_page && is_a_text_area) in
           wait_for field (fun () -> match expected with
               | Some expected -> Option.fold (held field) ~none:false ~some:(fun now ->
                   Page_insertion.has_changed expected now && shows expected now)
               | None -> letters_that_stay field = stay + how_many text);
           let now = answer field in
           let is_there = match expected, now with
             | Some expected, Says now -> shows expected now
             | (Some _ | None), (Says _ | Has_none | Unsaid) -> false in
           match before, now with
           | _ when is_there -> went_in
           | (Says _ | Has_none), Says held when not (is_blank held) && now <> before ->
             let doubt = if Option.is_some at then Doubt.Holds held else Doubt.Value_unsaid in
             Ok { Aim.said = sent; doubt = Some doubt; outcome }
           (* A terminal in a page hands its keys on to a shell, and its field stays empty. So does a field that makes
              nothing of them. The Keeper can tell the two apart in the picture. *)
           | (Says _ | Has_none | Unsaid), (Says _ | Has_none | Unsaid) ->
             Error (sent ^ at_rest
                    ^ ", and the field does not show that they went in. Look at the picture: if the text is there, as \
                       in a terminal, go on from there, and if it is not, type it again") in
         match field, observed with
         | Some field, (Some _ | None) when hides -> after_hidden_keys field
         | (Some _ | None), Some field -> after_keys field
         | (Some _ | None), None ->
           Ok { Aim.said = sent; doubt = (if Option.is_some doubt then doubt else unsaid); outcome })

  let key run (key : Keys.t) ~called ~times =
    let* unsaid, (_ : Mac.element option) = find_the_caret run in
    let* window = Aim_of.current run in
    let keys = if key.elsewhere = [] then [] else Mac.keyboard () in
    (* The app gets no shortcut from a page at rest. A person takes the item for the same thing. *)
    let is_for_the_menu = List.mem Command key.modifiers && Pages_of.may_rest run.pages window in
    let instead = ref "" and doubted = ref None in
    let+ () = one_by_one (List.init times Fun.id) ~what:(Some "presses") (fun _ ->
        match if is_for_the_menu then Hand_of.by_shortcut run key else None with
        | Some chosen ->
          let+ { Aim.said; doubt; outcome = _ } = chosen in
          instead := ": " ^ said;
          if Option.is_none !doubted then doubted := doubt
        | None ->
          let* { window; field = _; doubt } = keyboard run in
          if Option.is_none !doubted then
            doubted := (if is_for_the_menu && Option.is_none doubt then Some Doubt.Unheard_by_its_page else doubt);
          tap run window keys key) in
    let how_often = if times = 1 then "" else Printf.sprintf " %d times" times in
    { Aim.said = "pressed " ^ called ^ how_often ^ !instead;
      doubt = (if Option.is_some !doubted then !doubted else unsaid); outcome = None }

  (* -- A field as a whole. -- *)

  (* What goes in shows a moment later. An app can make something else of it, as when an amount gets its commas. *)
  let writing run element wanted write =
    let before = answer element in
    let took = write () in
    let shows () = match answer element with
      | Says now as said -> is_the_text element wanted now || said <> before
      | Has_none -> is_blank wanted
      | Unsaid -> false in
    (match took with
     | Took _ -> ignore (Aim_of.shows run element ~most:longest_for_a_text_to_show shows : bool)
     | Shows_nothing | Did_not_take | Broke_off _ -> ());
    took

  let set run element content ~wanted =
    writing run element wanted (fun () -> match Mac.write element "AXValue" content with
        | Ok () -> Took None
        | Error No_answer -> Broke_off unsure
        | Error (Gone | Not_offered | Code _) -> Did_not_take)

  (* A selection can move in stages. A prefix starting at zero is not
     enough. A page can omit paragraph breaks from the range length, in
     which case compare what it selected with the full text it reports. *)
  let selected_all_text element =
    match Mac.read element [ "AXSelectedText"; "AXValue" ] with
    | Ok [ selected; value ] ->
      (match Value.text selected, Value.text value with
       | Some chosen, Some whole when chosen <> "" && Tree_of.is_in_a_page element ->
         Words.same_text chosen whole || Words.same_text (chosen ^ "\n") whole
       | (Some _ | None), _ -> false)
    | Ok _ | Error _ -> false

  let select_all run (item : Mac.element Tree.item) =
    let element = item.element in
    let select characters is_selected =
      Mac.may_write element "AXSelectedTextRange"
      && Result.is_ok (Mac.write element "AXSelectedTextRange" (Span (0, characters)))
      && Aim_of.shows run element ~most:longest_for_a_text_to_show is_selected in
    if item.hides then
      (* Safari does not say how many characters such a field has. *)
      match hidden element with
      | Says now, _ when is_blank now -> true
      | Says now, _ -> let all = how_many now in select all (fun () -> snd (hidden element) = Some (0, all))
      | (Has_none | Unsaid), _ -> false
    else
      match Value.only character_count (Mac.read element [ "AXNumberOfCharacters" ]) with
      | Some 0 ->
        (match held element with
         | Some current -> is_the_text element "" current
         | None -> true)
      | Some characters ->
        select characters (fun () -> match caret element with
            | Some (count, 0, length) when count = characters && count > 0 ->
              length = count || (length >= 0 && length < count && selected_all_text element)
            | Some _ | None -> false)
      | None -> false

  (* As if somebody selected all that is there and typed over it, so that the app hears of it. *)
  let type_over run (item : Mac.element Tree.item) text =
    if takes_a_text run item.element && select_all run item then
      writing run item.element text (fun () -> insert run item.element text)
    else Did_not_take

  (* The caret can be in another part of the text around it, and then it says how far away that is. *)
  let brings_the_caret run element =
    Result.is_ok (Mac.write element "AXSelectedTextRange" (Span (0, 0)))
    && Aim_of.shows run element ~most:longest_for_a_text_to_show (fun () -> match caret element with
        | Some (_, 0, 0) -> true
        | Some _ | None -> false)

  (* The same with keys. *)
  let by_hand (run : Aim_of.t) (item : Mac.element Tree.item) text =
    let element = item.element in
    let is_a_part = Pages_of.is_in_a_text_of_webkit element in
    (* The cell of a table in a text can be a field that takes no keyboard. The text has it while the caret is there. *)
    let has_the_keyboard () =
      Aim_of.has_the_keyboard run element || (is_a_part && Aim_of.is_in_the_text_with_the_keyboard run element) in
    let comes () =
      if is_a_part && not (has_the_keyboard ()) then Aim_of.try_to_write element "AXSelectedTextRange" (Span (0, 0));
      Aim_of.shows run element ~most:longest_for_a_text_to_show has_the_keyboard in
    match strokes_for text ~in_lines:(item.role = Tree.text_area) with
    | Some strokes when comes () ->
      let is_empty = holds_nothing item in
      let is_ready () =
        if is_empty then not is_a_part || brings_the_caret run element else select_all run item in
      (match keyboard_for_a_text run with
       | Error _ -> Did_not_take
       | Ok _ when is_empty && List.is_empty strokes -> Took None
       | Ok _ when not (is_ready ()) -> Did_not_take
       | Ok { window; field = _; doubt = _ } ->
         let strokes = if List.is_empty strokes then [ Press Keys.backspace ] else strokes in
         match type_all run window strokes ~hides:item.hides ~break:(breaks_in run element) with
         | Error why -> Broke_off why
         | Ok () ->
           (* What is typed next goes on there. *)
           run.missing := None;
           let is_all_there () = holds item text in
           gets_there run element ~most:longest_for_a_text_to_show ~left:(List.length strokes) is_all_there;
           (* The letters that are still on their way would come in behind a value. *)
           (match run.in_time () with
            | Error why when not (is_all_there ()) ->
              Broke_off (why ^ ". Some of the text can be there: look at what it holds")
            | Ok () | Error _ -> Took None))
    | Some _ | None -> Did_not_take

  (* Chromium puts a value into a rich text without a word to its page, which goes on as if nothing were there or
     breaks. It tells the page of every key, and in a plain field of the value, too. WebKit tells its page:
     https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebCore/accessibility/AccessibilityRenderObject.cpp
     But it puts a value where the caret is, in place of the whole text around that, whatever the value is for. *)
  let write_over run (item : Mac.element Tree.item) text ~is_below_a_sheet =
    let element = item.element in
    let is_of_webkit = Pages_of.is_of_webkit element in
    let is_a_part = Pages_of.is_in_a_text_of_webkit element in
    let has_the_caret () =
      Aim_of.until run ~most:Hand.longest_for_the_caret (fun () -> Aim_of.says_that_it_has_it element) in
    let set_it () = set run element (Text text) ~wanted:text in
    let set_in_its_page () =
      if is_of_webkit && not (has_the_caret ()) then Did_not_take
      else match set_it () with
        (* A plain field of Safari has a part there, too. *)
        | Took _ when is_rich element && not is_of_webkit -> Took (Some Doubt.Unheard_by_its_page)
        | (Took _ | Shows_nothing | Did_not_take | Broke_off _) as took -> took in
    match type_over run item text with
    | (Took _ | Shows_nothing | Broke_off _) as took -> took
    | Did_not_take when not (Tree_of.is_in_a_page element) -> set_it ()
    | Did_not_take when is_of_webkit && not (Tree.is_field item) -> Did_not_take
    | Did_not_take when is_below_a_sheet ->
      let takes_only_keys = if is_of_webkit then item.hides || is_a_part else is_rich element in
      (match if takes_only_keys then Did_not_take else set_in_its_page () with
       | Did_not_take -> Broke_off (keys_go_to_the_sheet run ~over:"it")
       | (Took _ | Shows_nothing | Broke_off _) as took -> took)
    (* Safari tells its page nothing of a value that it puts into a field for a password:
       https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebCore/html/HTMLInputElement.h *)
    | Did_not_take when is_rich element || (is_of_webkit && (item.hides || is_a_part)) -> by_hand run item text
    | Did_not_take when item.hides -> set_it ()
    | Did_not_take ->
      (match if holds_nothing item then by_hand run item text else Did_not_take with
       | Broke_off _ as took -> took
       | Took _ as took when Option.fold (held element) ~none:true ~some:(is_the_text element text)
                              || is_rich element -> took
       | Took _ | Shows_nothing | Did_not_take -> set_in_its_page ())

  let fill run number text =
    let* item = Aim_of.usable run number in
    (* A page scrolls to a field that gets the caret, and one that is on its way there takes no text. *)
    let* item = if Option.is_some item.place then Ok item else Aim_of.into_view run item in
    let* window = Aim_of.current run in
    (* What the field holds afterwards says whether it took the text. *)
    let (_ : Doubt.t option) = Aim_of.attend run (Aim_of.own_window item.element ~otherwise:window) in
    (* A combo box opens by it, and a button or a link in the text does what it is for. *)
    let press () = match Aim_of.at_item run item with
      | Ok ({ Aim_of.there = Some there; _ } as spot) when item.role <> Tree.combo_box ->
        Option.fold (Tree_of.field_at there) ~none:false ~some:(Mac.same item.element)
        && Result.is_ok (Hand_of.press run spot { Steps.button = Left; count = 1; held = [] })
      | Ok _ | Error _ -> false in
    Aim_of.give_the_keyboard run item.element ~press;
    let is_below_a_sheet = Tree_of.is_below_a_sheet ~pid:run.pid item.element in
    (* Otherwise the keys that come next would go to the sheet, or to what else has the keyboard in the page. *)
    if not is_below_a_sheet && Aim_of.has_the_keyboard run item.element then run.missing := None
    else if is_below_a_sheet || Pages_of.is_of_webkit item.element then
      run.missing := Some { Aim_of.goal = In_field item.element; before = Aim_of.focused run };
    let called = Words.called ~number item.told in
    let filled doubt =
      let said = (if Option.is_none doubt then "filled " else "sent a value to ") ^ called in
      { Aim.said; doubt; outcome = Aim_of.landing run item } in
    let is_it wanted now =
      if item.hides then how_many now = dots_for wanted
      else is_the_text item.element wanted now || (is_blank wanted && is_blank now) in
    (* An app can make something else of a text, as when a phone number gets its dashes. One that leaves the field as it
       was, or empty, has not taken the text, whatever it says. *)
    let put wanted ~refused ~instead write =
      let before = answer_of item in
      match write () with
      | Broke_off why -> Error (called ^ ": " ^ why)
      | Did_not_take ->
        (* Somebody can have brought up another app before the first key. *)
        let refused = Fun.const (refused ^ instead ()) in
        Error (called ^ Result.fold (Aim_of.still_in_front run) ~ok:refused ~error:(fun why -> ": " ^ why))
      | (Took _ | Shows_nothing) as took ->
        let missing what = Error (called ^ what ^ ", though the app says that it took the value" ^ instead ()) in
        (* Its letters can come one after the other, and only their number tells when all of them are there. *)
        let has_it () = match answer_of item with
          | Says now -> is_it wanted now
          | Has_none -> is_blank wanted
          | Unsaid -> false in
        if item.hides then ignore (Aim_of.shows run item.element ~most:longest_for_a_text_to_show has_it : bool);
        let said_one = match before with Says _ -> true | Has_none | Unsaid -> false in
        let can_be_as_it_was now = before = Unsaid || Says now = before in
        match answer_of item with
        (* Another password can have as many letters. *)
        | Says now when item.hides && not (is_blank now) && can_be_as_it_was now ->
          missing " can still hold what it did before"
        | Says now when is_it wanted now ->
          let doubt = match took with
            | Took doubt -> doubt
            | Shows_nothing | Did_not_take | Broke_off _ -> None in
          Ok (if item.hides then Some Doubt.Value_hidden else doubt)
        | Says now when is_blank now -> missing " is empty"
        | Says now when can_be_as_it_was now -> missing (" holds " ^ Words.name now)
        | Says _ when item.hides -> missing " shows another number of letters than the text has"
        | Says now -> Ok (Some (Doubt.Holds now))
        | Has_none when is_blank wanted && said_one -> Ok (Some Doubt.Value_unsaid)
        | Has_none | Unsaid -> missing " does not say what it holds" in
    match Value.number (value item.element), float_of_string_opt (String.trim text) with
    | Some _, Some number ->
      let wanted = Tree.number number in
      (* It takes its value from a text. It says that it took a number, too, and does nothing with it:
         https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebCore/accessibility/AccessibilitySlider.cpp *)
      let content = if is_a_slider_of_webkit item then Text (Printf.sprintf "%.15g" number) else Number number in
      Result.map filled
        (put wanted ~refused:" takes no value" ~instead:(Fun.const "") (fun () ->
             set run item.element content ~wanted))
    | Some _, None -> Error (called ^ " holds a number, and this is none")
    | None, _ ->
      (* Meta+a selects all of the text that it is a part of, and a press by the app leaves the caret where it was. *)
      let by_keys () =
        if Tree.is_field item && Option.is_none (Tree_of.text_around item.element) then
          ": click it, press Meta+a and type"
        else ": with front, click where the text goes, and type" in
      let put_text text =
        put text ~refused:" does not take a text as a whole" ~instead:by_keys
          (fun () -> write_over run item text ~is_below_a_sheet) in
      (* Only an empty field between two passwords of as many letters tells that the app has taken the second one. *)
      let hides_as_many = item.hides && not (holds_nothing item) && holds item text in
      let* (_ : Doubt.t option) = if hides_as_many then put_text "" else Ok None in
      if hides_as_many && not (holds_nothing item) then
        Error (called ^ " does not say that it is empty, and the new text has as many letters as the old one"
               ^ by_keys ())
      else Result.map filled (put_text text)
end
