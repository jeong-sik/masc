open Mac_apps.Mac_port

(* [Asked] has when the app took the question, and [To_show] is for one whose page has not shown since. *)
type app = No_pages | Asked of float | To_show

type t = { apps : (int, app) Hashtbl.t; lock : Mutex.t }  (* by their pids *)

let create () = { apps = Hashtbl.create 8; lock = Mutex.create () }

let keep pages windows =
  Mutex.protect pages.lock (fun () ->
      Hashtbl.filter_map_inplace (fun pid app ->
          if List.exists (fun (window : window) -> window.pid = pid) windows then Some app else None) pages.apps)

(* https://github.com/electron/electron/blob/main/docs/tutorial/accessibility.md *)
let for_electron = "AXManualAccessibility"

(* A screen reader makes itself known with it, and Chrome goes by that. *)
let for_chrome = "AXEnhancedUserInterface"

(* Chromium has it on everything of its own, in a page and around it. *)
let its_number = "ChromeAXNodeId"

(* WebKit has it on everything in a page, and no other browser does. *)
let height_of_its_screen = "_AXPrimaryScreenHeight"

(* Both begin two seconds after they were asked last, and then have to go through the page. *)
let longest = 5.

(* A page goes through itself at once, and a large one takes some time for that. *)
let longest_to_tell = 0.3

(* An app has some groups around its page, and Chrome has its tabs and its buttons beside it. *)
let deepest_page = 20

type answer = Takes_it | Has_none | Not_now

let at_rest = "nothing of this window shows on the screen, so its page may draw nothing until some of it does"

module Make (Mac : S) = struct
  module Windows_of = Windows.Make (Mac)
  module Tree_of = Tree.Make (Mac)

  let is_of_chromium element = Option.is_some (Value.only Value.text (Mac.read element [ its_number ]))
  let is_of_webkit element = Option.is_some (Value.only Value.number (Mac.read element [ height_of_its_screen ]))

  let is_in_a_text_of_webkit element = is_of_webkit element && Option.is_some (Tree_of.text_around element)

  let view_around element =
    let rec out left element =
      if left = 0 then None
      else match Mac.read element [ height_of_its_screen; "AXParent" ] with
        | Ok [ height; around ] when Option.is_some (Value.number height) ->
          Option.bind (Value.element around) (out (left - 1))
        | Ok _ -> Some element
        | Error _ -> None in
    if is_of_webkit element then out Tree_of.deepest element else None

  let what_is_in_the_windows pid =
    let inside (_, window) = match Mac.read window [ "AXChildren" ] with
      | Ok [ them ] -> Value.elements them
      | Ok _ | Error _ -> [] in
    List.concat_map inside (Result.value (Windows_of.elements ~pid) ~default:[])

  let question pid =
    let app = Mac.app pid in
    match Mac.write app for_electron (Flag true) with
    | Ok () -> Takes_it
    (* It is just starting, or busy: the next one asks again. *)
    | Error (No_answer | Gone | Code _) -> Not_now
    | Error Not_offered ->
      match what_is_in_the_windows pid with
      | [] -> Not_now
      | them when not (List.exists is_of_chromium them) -> Has_none
      | _ :: _ ->
        (* Chrome does as it is asked, and can say all the same that it has no such attribute. *)
        (match Mac.write app for_chrome (Flag true) with
         | Error (No_answer | Gone) -> Not_now
         | Ok () | Error (Not_offered | Code _) -> Takes_it)

  let known pages pid = Mutex.protect pages.lock (fun () -> Hashtbl.find_opt pages.apps pid)
  let note pages pid app = Mutex.protect pages.lock (fun () -> Hashtbl.replace pages.apps pid app)

  let ask pages (clock : Clock.t) (window : window) =
    let pid = window.pid in
    let is_first = Mutex.protect pages.lock (fun () ->
        let is_new = not (Hashtbl.mem pages.apps pid) in
        if is_new then Hashtbl.replace pages.apps pid No_pages;
        is_new) in
    (* The app can take its time, and other Keepers look at other apps meanwhile. *)
    if is_first then
      match question pid with
      | Takes_it -> note pages pid (Asked (clock.now ()))
      | Has_none -> note pages pid No_pages
      | Not_now -> Mutex.protect pages.lock (fun () -> Hashtbl.remove pages.apps pid)
    else
      match known pages pid with
      | Some To_show when not (Windows_of.is_out_of_sight window) -> note pages pid (Asked (clock.now ()))
      | Some (To_show | No_pages | Asked _) | None -> ()

  let may_come pages (clock : Clock.t) pid = match known pages pid with
    | Some (Asked at) -> clock.now () -. at < longest
    | Some (No_pages | To_show) | None -> false

  let has_some pages pid = match known pages pid with
    | Some (Asked _ | To_show) -> true
    | Some No_pages | None -> false

  let has_to_show pages pid = note pages pid To_show

  let may_rest pages (window : window) = has_some pages window.pid && Windows_of.is_out_of_sight window

  (* Those that are in no other page. *)
  let pages_in (window : window) =
    let rec from ~left element = match Mac.read element [ "AXRole"; "AXChildren" ] with
      | Ok [ role; _ ] when Tree.text role = Tree.web_area -> [ element ]
      | Ok [ _; them ] when left > 0 -> List.concat_map (from ~left:(left - 1)) (Value.elements them)
      | Ok _ | Error _ -> [] in
    let listed = Result.value (Windows_of.elements ~pid:window.pid) ~default:[] in
    Option.fold (List.assoc_opt window.number listed) ~none:[] ~some:(from ~left:deepest_page)

  (* RenderAccessibilityImpl brings a page up to date before a HitTest and before a PerformAction, and tells of it at
     once. AppKit looks for a place in the uppermost window that the app has there. Where that is another one, the
     page is asked to come into view. It is there as a whole, so nothing scrolls. *)
  let wake (window : window) =
    let pages = lazy (pages_in window) in
    fun at -> match Mac.under (Mac.app window.pid) at with
      | Ok element when Tree_of.belongs element ~window:window.number -> ()
      | Ok _ | Error _ ->
        List.iter (fun page -> ignore (Mac.perform page "AXScrollToVisible" : (unit, trouble) result)) (Lazy.force pages)

  let place_of (window : window) element = match Tree_of.alone element with
    | Ok { place = Some place; _ } -> Tree.middle place
    | Ok _ | Error _ -> Tree.middle window.frame

  let catch_up pages (clock : Clock.t) (window : window) elements =
    if may_rest pages window then begin
      List.iter (wake window) (Tree.middle window.frame :: List.map (place_of window) elements);
      clock.sleep longest_to_tell
    end
end
