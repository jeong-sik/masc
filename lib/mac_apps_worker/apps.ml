open Mac_apps.Mac_port
open Result.Syntax

let longest_opening = 15.
let between_readings = 0.3

(* An app that comes up as it opens can take somebody to another space with it. *)
let between_glances = 0.03

(* An app that was started has its windows on the screen by then, or has said which file is in them. *)
let patience = 3.

let bare name = if Filename.check_suffix name ".app" then Filename.chop_suffix name ".app" else name

(* "notes.txt" or "notes". *)
let is_the_name (title : string) file =
  let title = Words.composed title and file = Words.composed (Filename.basename file) in
  Words.same_name title file || Words.same_name title (Filename.remove_extension file)

(* Also "notes.txt — Edited" or "garden – notes.txt", and not "old notes.txt.bak". *)
let has_the_name (title : string) file =
  let title = Words.composed title and name = Words.composed (Filename.basename file) in
  is_the_name title file || String.starts_with ~prefix:(name ^ " ") title || String.ends_with ~suffix:(" " ^ name) title

type document = This | Another | Unsaid

module Make (Mac : S) = struct
  module Windows_of = Windows.Make (Mac)
  module Active_of = Active.Make (Mac)

  (* macOS shows an app under a name of the language of the Mac, and its file has another. *)
  let is_called app (window : window) =
    let name = bare app in
    Words.same_name window.app name
    || match Mac.program window.pid with
    | None -> false
    | Some { bundle; path } ->
      Words.same_name bundle app || Words.same_name (bare (Filename.basename path)) name
      || (not (Filename.is_relative app) && Mac.real_path app = Some path)

  let path_of_window (window : window) = match Mac.program window.pid with
    | Some { path; bundle = _ } when path <> "" -> Some path
    | Some _ | None -> None

  let open_now () = Windows_of.(apps (read ()))

  let path_of app =
    if not (Filename.is_relative app) then
      Option.to_result (Mac.real_path app) ~none:(Printf.sprintf "there is nothing at %s" (Words.name app))
    else match Mac.with_bundle app with
      | Some path -> Ok path
      | None ->
        let is_it { shown_as; file_name; path = _ } =
          Words.(same_name shown_as (bare app) || same_name file_name (bare app)) in
        let runs () = Option.bind (List.find_opt (is_called app) (open_now ())) path_of_window in
        match List.filter is_it (Mac.installed ()) with
        | [ { path; _ } ] -> Ok path
        | found ->
          (* The one that runs is meant, and it can be in any folder. *)
          match runs (), found with
          | Some path, _ -> Ok path
          | None, [] ->
            Error (Printf.sprintf "there is no app %s on this Mac. Its bundle id or its path will do, too"
                     (Words.name app))
          | None, _ :: _ ->
            Error (Printf.sprintf "several apps are called %s. Give the path of one: %s" (Words.name app)
                     (String.concat ", " (List.map (fun (it : installed) -> it.path) found)))

  let running path =
    let runs window = path_of_window window = Some path in
    Option.map (fun (window : window) -> window.pid) (List.find_opt runs (open_now ()))

  (* -- Which window it is. -- *)

  let is_the_file file url =
    let url = Uri.of_string url in
    Uri.scheme url = Some "file"
    && Option.fold (Mac.real_path (Uri.pct_decode (Uri.path url))) ~none:false ~some:(Words.same_text file)

  let document_in ~elements file (window : window) =
    let url_of element = Value.only Value.text (Mac.read element [ "AXDocument" ]) in
    match Option.bind (List.assoc_opt window.number elements) url_of with
    | Some url when url <> "" -> if is_the_file file url then This else Another
    | Some _ | None -> Unsaid

  (* A reported document takes precedence. For Finder and similar
     apps a unique new, stable window named exactly for the item also
     identifies it. A decorated title can instead be a progress report. *)
  let that_shows file ~pid ~before ~previous ~late windows =
    let elements = Result.value (Windows_of.elements ~pid) ~default:[] in
    let documents = List.map (fun window -> document_in ~elements file window, window) windows in
    match List.assoc_opt This documents with
    | Some window -> Some (window, None)
    | None ->
      let unsaid = List.filter_map (fun (document, window) -> if document = Unsaid then Some window else None) documents in
      let has_come (window : window) = not (List.mem (window.number, window.title) before) in
      let is_named (window : window) = has_the_name window.title file in
      let fresh = List.filter has_come unsaid in
      let stable (window : window) = List.mem (window.number, window.title) previous in
      let unconfirmed window = Some (window, Some Doubt.File_unsaid) in
      match List.filter (fun (window : window) -> is_the_name window.title file) fresh with
      | [ window ] when stable window -> Some (window, None)
      | [ window ] when late -> unconfirmed window
      | [] when late ->
        (* Old windows whose titles mention the file cannot obscure the
           only newly named one. A tie within a group remains unresolved. *)
        (match List.filter is_named fresh with
         | [ window ] -> unconfirmed window
         | [] ->
           (match List.filter is_named unsaid, fresh with
            | [ window ], _ -> Some (window, Some Doubt.Open_before)
            | [], [ window ] -> unconfirmed window
            | [], ([] | _ :: _ :: _) | _ :: _ :: _, _ -> None)
         | _ :: _ -> None)
      | [] | _ :: _ -> None

  let launch (clock : Clock.t) ~path ~called ~file ~started ~meanwhile =
    let titled = List.map (fun (window : window) -> window.number, window.title) in
    let titles pid = titled (Windows_of.of_app pid).own in
    let before = Option.fold (running path) ~none:[] ~some:titles in
    let* pid = Mac.launch ~app:path ~file in
    started pid;
    let began = clock.now () in
    let due = ref began and last = ref [] in
    let read () =
      let own = (Windows_of.of_app pid).own and late = clock.now () -. began >= patience in
      let previous = !last in
      last := titled own;
      let shown = List.filter (fun (window : window) -> window.on_screen) own in
      match file, shown with
      | Some file, _ -> that_shows file ~pid ~before ~previous ~late own
      | None, window :: _ -> Some (window, None)
      (* It has some in another space. *)
      | None, [] -> if !last = previous || late then Option.map (fun window -> window, None) (List.nth_opt own 0) else None in
    let look () =
      meanwhile ();
      if clock.now () < !due then None
      else begin
        due := clock.now () +. between_readings;
        read ()
      end in
    match Clock.find clock ~every:between_glances ~most:longest_opening look, file with
    | Some found, _ -> Ok found
    | None, None ->
      Error (Printf.sprintf "%s runs and has opened no window in %s" (Words.name called) (Words.seconds longest_opening))
    | None, Some file ->
      let has = match (Windows_of.of_app pid).own with
        | [] -> "It has no window"
        | own -> "It has " ^ String.concat ", " (List.map Words.titled own) in
      Error (Printf.sprintf "%s was given the file, and no single window could be identified for %s after %s. %s" (Words.name called)
               (Words.name (Filename.basename file)) (Words.seconds longest_opening) has)

  (* One that has no window but in the Dock gets it out of there when macOS opens it again. *)
  let window_at_hand path =
    let is_at_hand (window : window) = window.on_screen || Active_of.shows_in_another_space window in
    Option.bind (running path) (fun pid -> List.find_opt is_at_hand (Windows_of.of_app pid).own)

  (* macOS can bring up an app that it opens again, so one with a window is left as it is. *)
  let opened clock ~path ~called ~file ~started ~meanwhile =
    let at_hand = match file with None -> window_at_hand path | Some _ -> None in
    match at_hand with
    | Some window -> Ok (window, None)
    | None -> launch clock ~path ~called ~file ~started ~meanwhile
end
