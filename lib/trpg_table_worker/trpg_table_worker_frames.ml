open Trpg_table
module Laws = Trpg_screen_laws

let ( let* ) = Result.bind

type entry = { number : int; label : string; opened : string option }
type listing = { entries : entry list; designs : string list }

type t = {
  flow : Flow.t;
  reader : string;
  changed : Eio.Condition.t;
  mutable held : Flow.screened option;
  mutable replaced : int;
  mutable problem : string option;
  mutable listing : listing;
  mutable listed : int;  (** How many times the listing changed. *)
}

let edition frames = Printf.sprintf "%s.%d" frames.reader frames.replaced
let ended_edition frames campaign = Printf.sprintf "%s.c%d" frames.reader campaign

let served frames = match frames.problem, frames.held with
  | Some why, (Some _ | None) -> Laws.Unreadable why
  | None, Some held -> Laws.Readable (edition frames, List.length held.lines, frames.listed)
  | None, None -> Laws.Readable (edition frames, 0, frames.listed)

let last_campaign (held : Flow.screened) = Trpg_campaigns_laws.number held.now.current.state

(* The log hands back the very lines that it decoded, unless the file is
   another one. *)
let rec starts_with before now = match before, now with
  | [], (_ : Log.line list) -> true
  | one :: before, other :: now -> one == other && starts_with before now
  | _ :: _, [] -> false

let listing_of (held : Flow.screened) =
  let designs = Result.to_option held.now.designs in
  let entry (tally : Tally.t) =
    { number = tally.number; label = Screen.label tally; opened = Screen.opened_from tally designs } in
  { entries = List.map entry held.every; designs = Screen.next_designs held.now }

let refresh frames =
  let before = served frames in
  (match Flow.screened frames.flow with
   | Error error -> frames.problem <- Some (Addon_records.Errors.message error)
   | Ok now ->
     let same held = Int.equal (last_campaign held) (last_campaign now) && starts_with held.Flow.lines now.lines in
     if not (Option.fold ~none:true ~some:same frames.held) then frames.replaced <- frames.replaced + 1;
     let listing = listing_of now in
     if listing <> frames.listing then begin
       frames.listing <- listing;
       frames.listed <- frames.listed + 1
     end;
     frames.held <- Some now;
     frames.problem <- None);
  if served frames <> before then Eio.Condition.broadcast frames.changed

let create flow ~reader =
  let frames = { flow; reader; changed = Eio.Condition.create (); held = None; replaced = 0; problem = None;
                 listing = { entries = []; designs = [] }; listed = 0 } in
  refresh frames;
  frames

let await_change frames before =
  Eio.Condition.loop_no_mutex frames.changed (fun () -> if served frames = before then None else Some ())

(* -- Whose lines. -- *)

type unserved = Unreadable of string | No_campaign of int

let last_lines frames = match frames.problem with
  | Some why -> Error (Unreadable why)
  | None -> Ok (edition frames, Option.fold ~none:[] ~some:(fun (held : Flow.screened) -> held.lines) frames.held)

let ended_lines frames campaign =
  match Flow.ended_lines frames.flow campaign with
  | Ok lines -> Ok (ended_edition frames campaign, lines)
  | Error error -> Error (Unreadable (Addon_records.Errors.message error))

let last frames = Option.fold ~none:0 ~some:last_campaign frames.held

let lines_of frames = function
  | None -> last_lines frames
  | Some campaign when Int.equal campaign (last frames) -> last_lines frames
  | Some campaign when 1 <= campaign && campaign < last frames -> ended_lines frames campaign
  | Some campaign ->
    (* While the folders cannot be read, a campaign that was not seen is not
       known to be missing. *)
    Error (match frames.problem with Some why -> Unreadable why | None -> No_campaign campaign)

(* -- Frames. -- *)

type page = { edition : string; total : int; shown : Yojson.Safe.t list }

let frame seq (table : State.t) : Yojson.Safe.t =
  `Assoc [ "seq", `Int seq; "at", `Float table.at; "theme", `String table.opened.theme;
           "language", `String table.opened.language; "lines", `List (Screen.lines (Some table));
           "dice", `List (Screen.dice table); "picture", Screen.picture_round table ]

let shown lines ~after ~most =
  let rec go seq table = function
    | line :: rest when seq <= after + most ->
      let* now = State.advance table line in
      let* later = go (seq + 1) (Some now) rest in
      Ok (if seq > after then frame seq now :: later else later)
    | [] | _ :: _ -> Ok [] in
  Result.map_error (fun (`Log_error why) -> Unreadable why) (go 1 None lines)

let page frames ~campaign ~after ~most =
  let* edition, lines = lines_of frames campaign in
  let* shown = shown lines ~after ~most in
  Ok { edition; total = List.length lines; shown }

(* -- Pictures. -- *)

type picture = Drawing | Drawn of Yojson.Safe.t | Refused of string | Not_asked | No_edition

let came round found (event : Event.t) =
  let of_it (picture : Event.picture) = Int.equal picture.of_round round in
  match event with
  | Picture_requested one when of_it one.picture -> Drawing
  | Picture_drawn one when of_it one.picture -> Drawn (Picture.to_json one.shapes)
  | Picture_refused one when of_it one.picture -> Refused one.reason
  | Picture_requested _ | Picture_drawn _ | Picture_refused _ | Campaign_opened _ | Design_applied _ | Pictures_chosen
  | Narration_requested _ | Scene_narrated _ | Epilogue _ | Narration_refused _ | Decision_asked _
  | Decision_answered _ | Decision_written _ | Declared _ | Operator_asked _ | Operator_answered _ | Round_closed _
  | Seat_joined _ | Follows_set _ | Ended _ -> found

let picture frames ~edition:asked ~round =
  let came lines = List.fold_left (List.fold_left (came round)) Not_asked lines in
  let is_of campaign = String.equal asked (ended_edition frames campaign) in
  if String.equal asked (edition frames) then Result.map (fun (_, lines) -> came lines) (last_lines frames)
  else
    match List.find_opt is_of (List.init (max 0 (last frames - 1)) succ) with
    | Some campaign -> Result.map (fun (_, lines) -> came lines) (ended_lines frames campaign)
    | None -> Ok No_edition

(* -- The campaigns. -- *)

let listing frames ~before ~most =
  match frames.problem with
  | Some why -> Error (Unreadable why)
  | None ->
    let below entry = Option.fold ~none:true ~some:(fun number -> entry.number < number) before in
    let named = List.filteri (fun at _ -> at < most) (List.filter below frames.listing.entries) in
    let entry one : Yojson.Safe.t =
      `Assoc [ "number", `Int one.number; "label", `String one.label;
               "opened", Option.fold ~none:`Null ~some:(fun text -> `String text) one.opened ] in
    Ok (`Assoc [ "total", `Int (List.length frames.listing.entries);
                 "current", (match last frames with 0 -> `Null | number -> `Int number);
                 "campaigns", `List (List.map entry named);
                 "designs", `List (List.map (fun text -> `String text) frames.listing.designs);
                 "listed", `Int frames.listed ])
