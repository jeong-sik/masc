open Mac_apps.Mac_port
open Result.Syntax

let between_keys = 0.003

(* A page takes a text a moment after it has said so. What is taken for lost goes in a second time. *)
let longest_for_a_text_to_show = 3.

(* What a reader sees as one letter goes into one key, however many characters make it up. *)
let letters text = List.rev (Uuseg_string.fold_utf_8 `Grapheme_cluster (fun letters letter -> letter :: letters) [] text)

let has_a_key_of_its_own letter = Char.code letter < 0x20

(* What a person presses for it. Where people chat, Enter alone sends the message. *)
let keys_for text ~in_lines =
  let lines = List.map letters (String.split_on_char '\n' text) in
  let typed = List.map Keys.typed in
  if List.exists (List.exists (String.exists has_a_key_of_its_own)) lines then None
  else match lines with
    | [] -> Some []
    | [ line ] -> Some (typed line)
    | first :: more when in_lines ->
      Some (typed first @ List.concat_map (fun line -> Keys.line_break :: typed line) more)
    | _ :: _ -> None

(* A page has a line break of its own behind the last line of a rich text, and letters that nobody sees in an empty one. *)
let is_the_text wanted now = Words.same_text wanted now || Words.same_text (wanted ^ "\n") now
let invisible = [ "\n"; "\u{200B}"; "\u{FEFF}" ]
let is_blank text =
  String.equal "" (List.fold_left (fun text it -> String_util.replace_substring ~needle:it ~by:"" text) text invisible)

let unsure = "the app stopped answering while it took the text: look at what it holds"

let unheard =
  "the page may not have heard of it, as when its button to send stays off: click the field, press Meta+a and type instead"

module Make (Mac : S) = struct
  module Tree_of = Tree.Make (Mac)
  module Aim_of = Aim.Make (Mac)
  module Hand_of = Hand.Make (Mac)
  module Pages_of = Pages.Make (Mac)

  type keyboard = {
    window : window;  (* a key goes to this one *)
    field : Mac.element option;  (* and there to this, if the app says so *)
    doubt : string option;
  }

  let keyboard (run : Aim_of.t) =
    let* () = Aim_of.still_in_front run in
    let* window = Aim_of.current run in
    let doubt = Aim_of.attend run (Aim_of.takes_keys run window) in
    match Aim_of.focused run with
    | None -> Ok { window; field = None; doubt }
    | Some element when Tree_of.belongs element ~window:run.window ->
      Ok { window = Aim_of.own_window element ~otherwise:window; field = Some element; doubt }
    | Some _ -> Error "another window of the app has the keyboard: click in this one, where the keys are to go"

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

  (* Each of them in its turn. A Keeper that hears how far it got does not send the first ones again. *)
  let one_by_one ~what them tap =
    let all = List.length them in
    let rec from so_far = function
      | [] -> Ok ()
      | next :: more ->
        (match tap next with
         | Ok () -> from (so_far + 1) more
         | Error _ as refused when so_far = 0 -> refused
         | Error why -> Error (Printf.sprintf "%s. %d of the %d %s went in before that" why so_far all what)) in
    from 0 them

  type took =
    | Took of string option  (* and what is to doubt about it *)
    | Did_not_take
    | Broke_off of string  (* and why. Some of it can be there *)

  let caret element = match Mac.read element [ "AXNumberOfCharacters"; "AXSelectedTextRange" ] with
    | Ok [ characters; chosen ] ->
      (match Value.number characters, Value.span chosen with
       | Some characters, Some (from, length) -> Some (Float.to_int characters, from, length)
       | (Some _ | None), _ -> None)
    | Ok _ | Error _ -> None

  (* Chromium says that it takes one, and does nothing with it. *)
  let takes_a_text element = Mac.may_write element "AXSelectedText" && not (Pages_of.is_of_chromium element)

  (* Any text that goes in moves the caret. Other apps, too, say that they take one and leave everything as it is. *)
  let insert run element text =
    let before = caret element in
    match Mac.write element "AXSelectedText" (Text text) with
    | Ok () ->
      let has_moved () = caret element <> before in
      if Option.is_none before || Aim_of.until run ~most:longest_for_a_text_to_show has_moved then Took None
      else Did_not_take
    | Error No_answer -> Broke_off unsure
    | Error (Gone | Not_offered | Code _) -> Did_not_take

  (* What is typed after a press on a field is meant for this field. *)
  let find_the_caret (run : Aim_of.t) = match !(run.missing) with
    | None -> Ok None
    | Some caret ->
      (match Aim_of.focused run with
       | Some now when Aim_of.is_missing run caret ->
         let where = Result.fold (Tree_of.alone now) ~error:Fun.id
             ~ok:(fun (item : Mac.element Tree.item) -> Words.known item.told) in
         Error ("the caret is not in the field that was clicked, and this would go to another place: " ^ where)
       | (Some _ | None) as now ->
         run.missing := None;
         Ok (if Option.is_some now || Aim_of.has_the_keyboard run caret.field then None
             else Some "the app does not say where the caret is"))

  let type_all run window keys =
    let layout = Mac.keyboard () in
    one_by_one keys ~what:"letters" (fun key ->
        let* () = Aim_of.still_in_front run in
        tap run window layout key)

  let text run text =
    let* unsaid = find_the_caret run in
    let* { window; field; doubt } = keyboard run in
    let at = Option.bind field (fun field -> Result.to_option (Tree_of.alone field)) in
    let into = Option.fold at ~none:"" ~some:(fun (item : Mac.element Tree.item) -> " into " ^ Words.called item.told) in
    let typed = Printf.sprintf "typed %d letters%s" (List.length (letters text)) into in
    let at_once field = if takes_a_text field then insert run field text else Did_not_take in
    match Option.fold field ~none:Did_not_take ~some:at_once with
    | Took doubt -> Ok { Aim.said = typed; doubt; landing = None }
    | Broke_off why -> Error why
    | Did_not_take ->
      let in_lines = Option.fold at ~none:false ~some:(fun (item : Mac.element Tree.item) ->
          item.role = Tree.text_area && Tree_of.is_in_a_page item.element) in
      (match keys_for text ~in_lines with
       | None ->
         Error "what has the keyboard takes keys and no whole text, and a line break or a tab is a key of its own there: \
                type the parts and press Enter or Tab between them"
       | Some keys ->
         let+ () = type_all run window keys in
         { Aim.said = typed ^ ", key by key"; doubt = (if Option.is_some doubt then doubt else unsaid);
           landing = None })

  let key run (key : Keys.t) ~called ~times =
    let* unsaid = find_the_caret run in
    let* window = Aim_of.current run in
    let keys = if key.elsewhere = [] then [] else Mac.keyboard () in
    (* The app gets no shortcut from a page at rest. A person takes the item for the same thing. *)
    let is_for_the_menu = List.mem Command key.modifiers && Option.is_some (Pages_of.may_rest run.pages window) in
    let instead = ref "" and doubted = ref None in
    let+ () = one_by_one (List.init times Fun.id) ~what:"presses" (fun _ ->
        match if is_for_the_menu then Hand_of.by_shortcut run key else None with
        | Some chosen ->
          let+ { Aim.said; doubt; landing = _ } = chosen in
          instead := ": " ^ said;
          doubted := doubt
        | None ->
          let* { window; field = _; doubt } = keyboard run in
          doubted := doubt;
          tap run window keys key) in
    let how_often = if times = 1 then "" else Printf.sprintf " %d times" times in
    { Aim.said = "pressed " ^ called ^ how_often ^ !instead;
      doubt = (if Option.is_some !doubted then !doubted else unsaid); landing = None }

  (* -- A field as a whole. -- *)

  let value element = match Mac.read element [ "AXValue" ] with Ok [ value ] -> value | Ok _ | Error _ -> Nothing

  let held element = match value element with
    | Text now -> Some now
    | Number now -> Some (Tree.number now)
    | Nothing | Unread | Flag _ | Element _ | Many _ | Place _ | Extent _ | Span _ -> None

  let holds element text = Option.fold (held element) ~none:false ~some:(is_the_text text)
  let holds_nothing element = Option.fold (held element) ~none:false ~some:is_blank

  (* What goes in shows a moment later. An app can make something else of it, as when an amount gets its commas. *)
  let writing run element wanted write =
    let before = held element in
    let took = write () in
    let shows () = Option.is_none (held element) || holds element wanted || held element <> before in
    (match took with
     | Took _ -> ignore (Aim_of.shows run element ~most:longest_for_a_text_to_show shows : bool)
     | Did_not_take | Broke_off _ -> ());
    took

  let set run element content ~wanted =
    writing run element wanted (fun () -> match Mac.write element "AXValue" content with
        | Ok () -> Took None
        | Error No_answer -> Broke_off unsure
        | Error (Gone | Not_offered | Code _) -> Did_not_take)

  (* Whether all that is there is selected, or nothing is there. A page selects it a moment later, and counts it without
     the breaks between its paragraphs. *)
  let select_all run element =
    let before = caret element in
    match Value.only Value.number (Mac.read element [ "AXNumberOfCharacters" ]) with
    | Some 0. -> true
    | Some characters when Mac.may_write element "AXSelectedTextRange" ->
      let characters = Float.to_int characters in
      let breaks = List.length (String.split_on_char '\n' (Option.value (held element) ~default:"")) - 1 in
      let is_selected () = match caret element with
        | Some (_, 0, length) as now -> length > 0 && (now <> before || length + breaks >= characters)
        | Some _ | None -> false in
      Result.is_ok (Mac.write element "AXSelectedTextRange" (Span (0, characters)))
      && Aim_of.shows run element ~most:longest_for_a_text_to_show is_selected
    | Some _ | None -> false

  (* As if somebody selected all that is there and typed over it, so that the app hears of it. *)
  let type_over run element text =
    if takes_a_text element && select_all run element then
      writing run element text (fun () -> insert run element text)
    else Did_not_take

  (* The page goes on with a long text after its last key. *)
  let rec wait_for_all run element text ~left =
    let before = held element in
    let has_moved () = holds element text || held element <> before in
    if left > 0 && Aim_of.shows run element ~most:longest_for_a_text_to_show has_moved && not (holds element text) then
      wait_for_all run element text ~left:(left - 1)

  (* The same with keys. *)
  let by_hand run (item : Mac.element Tree.item) text =
    let element = item.element in
    let has_the_keyboard () = Aim_of.has_the_keyboard run element in
    let comes () = Aim_of.shows run element ~most:longest_for_a_text_to_show has_the_keyboard in
    match keys_for text ~in_lines:(item.role = Tree.text_area) with
    | Some keys when comes () ->
      let is_empty = holds_nothing element in
      (match keyboard run with
       | Error _ -> Did_not_take
       | Ok _ when is_empty && keys = [] -> Took None
       | Ok _ when not (is_empty || select_all run element) -> Did_not_take
       | Ok { window; field = _; doubt = _ } ->
         let keys = if keys = [] then [ Keys.backspace ] else keys in
         match type_all run window keys with
         | Error why -> Broke_off why
         | Ok () -> wait_for_all run element text ~left:(List.length keys); Took None)
    | Some _ | None -> Did_not_take

  (* What stands in a rich text are elements of their own. An empty one looks like a plain field. *)
  let is_rich element = match Mac.read element [ "AXChildren" ] with
    | Ok [ parts ] -> not (List.is_empty (Value.elements parts))
    | Ok _ | Error _ -> false

  (* Chromium puts a value into a rich text without a word to its page, which goes on as if nothing were there or
     breaks. It tells the page of every key, and in a plain field of the value, too. *)
  let write_over run (item : Mac.element Tree.item) text =
    let element = item.element in
    let set_it () = set run element (Text text) ~wanted:text in
    match type_over run element text with
    | (Took _ | Broke_off _) as took -> took
    | Did_not_take when item.hides || not (Tree_of.is_in_a_page element) -> set_it ()
    | Did_not_take when is_rich element -> by_hand run item text
    | Did_not_take ->
      (match if holds_nothing element then by_hand run item text else Did_not_take with
       | Broke_off _ as took -> took
       | Took _ as took when holds element text || is_rich element -> took
       | Took _ | Did_not_take ->
         (match set_it () with
          | Took _ when is_rich element -> Took (Some unheard)
          | (Took _ | Did_not_take | Broke_off _) as took -> took))

  let fill run number text =
    let* item = Aim_of.usable run number in
    (* A page scrolls to a field that gets the caret, and one that is on its way there takes no text. *)
    let item = if Option.is_some item.place then item else Result.value (Aim_of.into_view run item) ~default:item in
    let* window = Aim_of.current run in
    (* What the field holds afterwards says whether it took the text. *)
    let (_ : string option) = Aim_of.attend run (Aim_of.own_window item.element ~otherwise:window) in
    let called = Words.called ~number item.told in
    let filled doubt = Ok { Aim.said = "filled " ^ called; doubt; landing = Aim_of.landing run item } in
    let ended ~wanted ~refused = function
      | Broke_off why -> Error (called ^ ": " ^ why)
      | Did_not_take -> Error (called ^ refused)
      | Took doubt ->
        (match held item.element with
         | Some now when not (is_the_text wanted now || (item.hides && now <> "")) ->
           filled (Some ("it now holds " ^ Words.name now))
         | Some _ | None -> filled doubt) in
    Aim_of.try_to_write item.element "AXFocused" (Flag true);
    match Value.number (value item.element), float_of_string_opt (String.trim text) with
    | Some _, Some number ->
      let wanted = Tree.number number in
      ended ~wanted ~refused:" takes no value" (set run item.element (Number number) ~wanted)
    | Some _, None -> Error (called ^ " holds a number, and this is none")
    | None, _ ->
      ended ~wanted:text ~refused:" does not take a text as a whole: click it, press Meta+a and type"
        (write_over run item text)
end
