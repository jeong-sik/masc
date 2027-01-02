open Mac_apps.Mac_port
open Result.Syntax

(* Bytes of a list. The host puts a much longer answer into a file, where a Keeper does not see it at once. *)
let longest_list = 8_000

type shared = { limits : View.limits; clock : Clock.t; pages : Pages.t; ending : Ending.t; active : Active.t }

(* So long between two readings of a window that waits for its page. *)
let between_readings = 0.2

(* An app that has just opened something can be busy with it. *)
let longest_silence = 6.

module Make (Mac : S) = struct
  module Tree_of = Tree.Make (Mac)
  module Menus_of = Menus.Make (Mac)
  module Desk_of = Desk.Make (Mac)
  module Eye_of = Eye.Make (Mac)
  module Pages_of = Pages.Make (Mac)
  module Windows_of = Windows.Make (Mac)
  module Apps_of = Apps.Make (Mac)

  (* -- Windows. -- *)

  let not_open number = Printf.sprintf "there is no window %d: mac_windows names those that are open" number

  let size limits window =
    let wide, high = View.size (View.of_window limits window.frame) in
    Printf.sprintf "%dx%d" wide high

  let window_line limits (window : window) =
    Printf.sprintf "  %d%s %s%s" window.number (if window.title = "" then "" else " " ^ Words.name window.title)
      (size limits window) (if window.on_screen then "" else ", not on the screen now")

  (* -- Elements. -- *)

  type numbered = { number : int; item : Mac.element Tree.item }

  let numbered desk ~pid = List.map (fun (item : Mac.element Tree.item) ->
      { number = Desk_of.number desk ~pid item.element; item })

  (* A sheet can stand out over the edge of its window, where the picture has no place for it. *)
  let middle_in view (item : Mac.element Tree.item) =
    Option.bind item.place (fun place ->
        let middle = View.middle (View.area view place) in
        if View.holds view middle then Some middle else None)

  let line ~middle { number; item } =
    let at = Option.fold middle ~none:"" ~some:(fun middle -> " at " ^ Words.at middle) in
    String.make item.depth ' ' ^ Words.called ~number item.told ^ at ^ Words.state item.told

  (* The lines that there is room for, and how many elements have none. *)
  let told desk view items =
    let rec take room = function
      | [] -> [], 0
      | ({ number; item } as numbered) :: more as all ->
        let middle = middle_in view item in
        let line = line ~middle numbered in
        let left = room - String.length line - 1 in
        if left < 0 then begin
          List.iter (fun { number; item } -> Desk_of.see desk number item.told) all;
          [], List.length all
        end else begin
          Desk_of.tell desk number item.told;
          Desk_of.tell_place desk number middle;
          let lines, untold = take left more in
          line :: lines, untold
        end in
    take longest_list items

  let has_moved desk view { number; item } =
    let is_there at = Option.fold item.place ~none:false ~some:(fun place -> View.contains (View.area view place) at) in
    Option.fold (Desk_of.place desk number) ~none:false ~some:(fun at -> not (is_there at))

  (* Of these the Keeper knows those that it has read of, now or before. *)
  let tell_list desk (window : window) items =
    let is_known { number; item = _ } = Option.is_some (Desk_of.find desk ~pid:window.pid number) in
    Desk_of.tell_list desk ~window:window.number
      (List.filter_map (fun numbered -> if is_known numbered then Some numbered.number else None) items)

  let left_out ~untold { Tree.items = _; beyond; has_a_page = _; cut } =
    (if untold = 0 then []
     else [ Printf.sprintf "%d more have no room here: name a region or an element to list what is there." untold ])
    @ (if beyond = 0 then [] else [ Printf.sprintf "%d more are scrolled out of view." beyond ])
    @ Option.to_list (Option.map (fun why -> String.capitalize_ascii (Tree.why_cut_short why) ^ ".") cut)

  let page_to_come shared window (seen : _ Tree.seen) =
    if seen.has_a_page || not (Pages_of.may_rest shared.pages window) then None
    else
      let further = match Windows_of.state_of_the_screen () with
        | Some state -> ", and " ^ state
        | None -> ": do one run with front, and later ones can do without" in
      Some ("Its page is not in this list yet. It tells of itself only after some of the window has shown" ^ further)

  let further shared window ~untold seen =
    left_out ~untold seen @ Option.to_list (Option.map (fun why -> why ^ ".") (page_to_come shared window seen))

  let not_listed (window : window) =
    if window.on_screen then "macOS lists none for this window: it is a part of another one"
    else
      "in another space macOS lists those of one window of an app, the one that the app works in. A run in this window \
       makes it that one, also when it only waits"

  let rec elements_of shared (window : window) =
    Pages_of.ask shared.pages shared.clock window;
    let* element = match Windows_of.elements ~pid:window.pid with
      | Error No_answer -> Error Tree.no_answer
      | Error (Gone | Not_offered | Code _) ->
        Error (if Mac.may_control () then "this app tells of none"
               else "macOS does not let masc read other apps, and mac_windows says who can change that")
      | Ok listed -> Option.to_result (List.assoc_opt window.number listed) ~none:(not_listed window) in
    let read ~pages =
      Pages_of.catch_up shared.pages shared.clock window pages;
      Tree_of.in_window window element in
    let* seen = read ~pages:[] in
    let* seen = match Tree.pages seen.items with
      (* Each of them has to be asked by itself. *)
      | _ :: _ :: _ as pages when Pages_of.may_rest shared.pages window -> read ~pages
      | [] | [ _ ] | _ :: _ :: _ -> Ok seen in
    if Pages_of.may_come shared.pages shared.clock window.pid && not seen.has_a_page then begin
      shared.clock.sleep between_readings;
      elements_of shared window
    end else begin
      if Option.is_some (page_to_come shared window seen) then Pages_of.has_to_show shared.pages window.pid;
      Ok seen
    end

  let read shared desk (window : window) =
    let+ seen = elements_of shared window in
    let view = View.of_window shared.limits window.frame in
    let placed ({ place; told; _ } : Mac.element Tree.item) =
      Option.map (fun place -> View.area view place, told) place in
    Desk_of.tell_places desk ~window:window.number (List.filter_map placed (Tree.from_the_back seen.items));
    seen

  let was_busy shared (window : window) =
    let { Clock.now; sleep = _ } = shared.clock in
    let began = now () in
    let answers () = match Mac.read (Mac.app window.pid) [ "AXFrontmost" ] with
      | Error No_answer -> false
      | Ok _ | Error (Gone | Not_offered | Code _) -> true in
    let (_ : bool) = Clock.until shared.clock ~every:between_readings ~most:longest_silence answers in
    now () -. began >= between_readings

  (* It draws after that what it was busy with, and the window can have another size by then. *)
  let once_it_answers shared (window : window) =
    if was_busy shared window then begin
      shared.clock.sleep between_readings;
      Option.value (Windows_of.find window.number) ~default:window
    end else window

  (* -- Pictures. -- *)

  let whole_picture shared eye ?step (window : window) =
    let view = View.of_window shared.limits window.frame in
    let region = View.whole view in
    let+ png =
      Eye_of.picture eye window.number (View.part view region) ~width:region.width ~height:region.height in
    { Part.png; window; region; width = region.width; height = region.height; step }

  (* The Keeper has places in the window as it is. *)
  let tell_size shared desk (window : window) =
    Desk_of.tell_size desk ~window:window.number (View.size (View.of_window shared.limits window.frame))

  let close_up shared eye ?step (window : window) region =
    let view = View.of_window shared.limits window.frame in
    let wide, high = View.size view in
    let* region =
      Option.to_result (View.cut view region)
        ~none:(Printf.sprintf "this part is not in the window, which is %dx%d" wide high) in
    let part = View.part view region in
    let* sharpness = Eye_of.sharpness eye window.number in
    let width, height = View.close_up shared.limits ~sharpness part in
    let+ png = Eye_of.picture eye window.number part ~width ~height in
    { Part.png; window; region; width; height; step }

  let as_it_was shared window = if Pages_of.may_rest shared.pages window then Some Doubt.Old_picture else None

  let shown shared window = function
    | Ok (picture : Part.picture) ->
      let sentence doubt = String.capitalize_ascii (Doubt.words doubt) ^ "." in
      let doubt = Option.to_list (Option.map sentence (as_it_was shared window)) in
      [ Part.Lines (("Picture: " ^ Part.caption picture ^ ".") :: doubt); Picture picture ]
    | Error why ->
      let screen =
        Option.fold (Windows_of.state_of_the_screen ()) ~none:"" ~some:(fun state ->
            ". " ^ String.capitalize_ascii state) in
      [ Part.Lines [ Printf.sprintf "No picture: %s%s." why screen ]; Untaken { window; screen = Mac.screen (); why } ]

  (* -- What a Keeper asks to see. -- *)

  let titled limits (window : window) =
    Printf.sprintf "%s of %s, %s." (String.capitalize_ascii (Words.titled window)) window.app (size limits window)

  let window shared eye desk (window : window) =
    let window = once_it_answers shared window in
    let picture = whole_picture shared eye window in
    let seen = read shared desk window in
    if Result.is_ok picture || Result.is_ok seen then tell_size shared desk window;
    let list = match seen with
      | Error why -> [ Printf.sprintf "No elements: %s." why ]
      | Ok seen ->
        let pid = window.pid in
        let items = numbered desk ~pid seen.items in
        let view = View.of_window shared.limits window.frame in
        let lines, untold = told desk view items in
        tell_list desk window items;
        ("Elements in view:" :: lines) @ further shared window ~untold seen in
    (Part.Lines [ titled shared.limits window ] :: shown shared window picture) @ [ Part.Lines list ]

  let region shared eye desk (window : window) region =
    let window = once_it_answers shared window in
    let* picture = close_up shared eye window region in
    tell_size shared desk window;
    let view = View.of_window shared.limits window.frame in
    let list = match read shared desk window with
      | Error why -> [ Printf.sprintf "No elements: %s." why ]
      | Ok seen ->
        let pid = window.pid in
        let there (item : Mac.element Tree.item) =
          Option.fold item.place ~none:false ~some:(fun place ->
              View.contains picture.region (View.middle (View.area view place))) in
        let lines, untold = told desk view (numbered desk ~pid (List.filter there seen.items)) in
        ("Elements in it:" :: lines) @ further shared window ~untold { seen with beyond = 0 } in
    Ok ((Part.Lines [ titled shared.limits window ] :: shown shared window (Ok picture)) @ [ Part.Lines list ])

  (* A text goes on from one of its bytes, for one that has no room in an answer. *)
  let text_of value ~from ~read_on =
    let length = String.length value in
    let from = String_util.utf8_char_boundary value (min from length) in
    let part = String_util.utf8_prefix ~max_bytes:longest_list (String.sub value from (length - from)) in
    let next = from + String.length part in
    [ Printf.sprintf "Its text%s:" (if from = 0 then "" else Printf.sprintf " from byte %d" from); part ]
    @ if next < length then [ Printf.sprintf "%d more bytes: %s" (length - next) (read_on next) ] else []

  let element shared eye desk (window : window) number ~from ~read_on =
    let window = once_it_answers shared window in
    let pid = window.pid in
    let* element, _ =
      Option.to_result (Desk_of.find desk ~pid number)
        ~none:(Printf.sprintf "no list has given you an element %d of this app: look at the window first" number) in
    (* The app can have another window in front by now. *)
    let window =
      if Tree_of.belongs element ~window:window.number then window
      else Option.value (Option.bind (Mac.window_of element) Windows_of.find) ~default:window in
    Pages_of.catch_up shared.pages shared.clock window [ element ];
    let* seen = Tree_of.whole ~pid element in
    tell_size shared desk window;
    let view = View.of_window shared.limits window.frame in
    (* A list cuts what it says of an element. *)
    let is_cut text = String.length text > Words.longest_name in
    let value = Option.value (Value.only Value.text (Mac.read element [ "AXValue" ])) ~default:"" in
    let name = match seen.items with
      | { Tree.told; _ } :: _ when not (String.equal told.name (String.trim value)) -> told.name
      | _ -> "" in
    let whole = String.concat "\n" (List.filter is_cut [ name; value ]) in
    let text = if whole <> "" || from > 0 then text_of whole ~from ~read_on else [] in
    let picture = match seen.items with
      | { place = Some place; _ } :: _ when from = 0 ->
        shown shared window (close_up shared eye window (View.area view place))
      | _ -> [] in
    let lines, untold = told desk view (numbered desk ~pid seen.items) in
    Ok ((Part.Lines [ titled shared.limits window ] :: picture) @ [ Part.Lines (lines @ left_out ~untold seen @ text) ])

  (* -- All that is open. -- *)

  let permissions () =
    let holder = Option.fold (Mac.holder ()) ~none:"the app that masc was started in" ~some:Words.name in
    let missing what where =
      Printf.sprintf "macOS does not let masc %s. Somebody at this Mac has to allow %s in System Settings > Privacy & \
                      Security > %s and then start it again." what holder where in
    (if Mac.may_control () then [] else [ missing "read and use other apps" "Accessibility" ])
    @ if Mac.may_record () then [] else [ missing "take pictures of them" "Screen & System Audio Recording" ]

  let overview shared ~app =
    let all = Windows_of.read () and front = Mac.app_in_front () in
    let is_meant window = Option.fold app ~none:true ~some:(fun app -> Apps_of.is_called app window) in
    let of_one ({ pid; app; _ } : window) = match (Windows_of.of_app ~all pid).own with
      | [] -> []
      | windows ->
        let bundle = match Mac.program pid with
          | Some { bundle; path = _ } when bundle <> "" -> Printf.sprintf " (%s)" bundle
          | Some _ | None -> "" in
        (app ^ bundle ^ if front = Some pid then ", in front" else "")
        :: List.map (window_line shared.limits) windows in
    let screen =
      let line state = String.capitalize_ascii state ^ "." in
      Option.to_list (Option.map line (Windows_of.state_of_the_screen ())) in
    let lines = match List.concat_map of_one (List.filter is_meant (Windows_of.apps all)), app with
      | [], Some app ->
        [ Printf.sprintf "No window of an app called %s is open. An open step of mac_run starts it." (Words.name app) ]
      | [], None -> [ "No window is open." ]
      | lines, _ -> lines in
    [ Part.Lines (permissions () @ screen @ lines) ]

  (* The window with this number, or the one that an app has in front of its others. *)
  let the_window ~number = Option.to_result (Windows_of.find number) ~none:(not_open number)

  let window_of_app app =
    let all = Windows_of.read () in
    let first_of (window : window) = List.nth_opt (Windows_of.of_app ~all window.pid).own 0 in
    Option.to_result (Option.bind (List.find_opt (Apps_of.is_called app) (Windows_of.apps all)) first_of)
      ~none:(Printf.sprintf "no window of an app called %s is open: an open step of mac_run starts it" (Words.name app))

  let menu (window : window) path =
    let* bar = Menus_of.bar (Mac.app window.pid) in
    let+ entries, issue = Menus_of.entries_at bar ~above:"the menu bar" path in
    let where = match path with
      | [] -> "The menu bar of " ^ window.app
      | path -> String.concat " > " (List.map Words.name path) in
    let rec that_fit room = function
      | [] -> []
      | entry :: more as all ->
        let line = "  " ^ Menus.line entry in
        let left = room - String.length line - 1 in
        if left < 0 then [ Printf.sprintf "%d more have no room here." (List.length all) ]
        else line :: that_fit left more in
    let notice = Option.fold issue ~none:[] ~some:(fun why -> [ "Incomplete menu: " ^ why ]) in
    [ Part.Lines ((where ^ ":") :: (notice @ that_fit longest_list entries)) ]
end
