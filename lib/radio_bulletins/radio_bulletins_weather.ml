module Clip = Radio_bulletins_clip
module Laws = Radio_bulletins_laws
module Regions = Radio_bulletins_regions
module Report = Radio_reports.Weather
module Settings = Radio_reports.Settings
module Voice = Radio_sounds.Voice

open Result.Syntax

type edition = Regions.t Laws.edition

type t = {
  env : Eio_unix.Stdenv.base;
  reading : Radio_voices.Reading.t;
  endings : Radio_voices.Machine.preset option;
  pace : Regions.pace;
  settings : string;
  warn : string -> unit;
  mutable channels : string list;
  mutable latest : edition option;
  mutable cuts : edition list;  (** Everything that somebody may still hear. *)
  mutable next : float;  (** Nobody is asked before this instant. *)
}

let create env reading ~endings pace ~settings ~warn =
  { env; reading; endings; pace; settings; warn; channels = []; latest = None; cuts = []; next = 0. }

(* -- Who wants it. -- *)

let configure t channels =
  if not (List.equal String.equal channels t.channels) then begin
    t.channels <- channels;
    t.next <- 0.;
    if channels = [] then begin
      t.latest <- None;
      t.cuts <- []
    end
  end

(* While nobody can read the settings, no channel wants the weather. *)
let reconcile t =
  let channels = Settings.weather_channels t.settings in
  configure t (Result.value channels ~default:[]);
  Result.map ignore channels

(* -- Once an hour. -- *)

let look_again = 120.
let hour = 3600.

let edition (recorded : Regions.t) : edition =
  { Laws.ed_hour = recorded.report.observed; ed_file = recorded;
    ed_places = List.map (fun (ending : Regions.ending) -> ending.place) recorded.endings }

let file (recorded : Regions.t) = (recorded.clip.file :> string)
let same one other = String.equal (file one) (file other)

let publish t ~changed (recorded : Regions.t) =
  let fresh = edition recorded and lasts = Report.expires recorded.report - recorded.report.observed in
  if Laws.takes_over same t.latest fresh then begin
    t.cuts <- Laws.served same lasts t.cuts fresh;
    t.latest <- Some fresh;
    t.next <- Float.of_int recorded.report.observed +. hour;
    changed t.channels
  end

let holds report now = Report.holds report ~at:(int_of_float (Float.floor now))
let hour_of (edition : edition) = edition.ed_hour

let refresh t limits ~fetch ~now ~on_air ~changed =
  let* () = reconcile t in
  let asked = t.channels and began = now () in
  if began < t.next || asked = [] || not (on_air asked) then Ok false
  else
    let* (report : Report.t) = fetch () in
    t.next <- began +. look_again;
    if Option.fold ~none:false ~some:(fun latest -> report.observed <= hour_of latest) t.latest then Ok true
    else
      let still_asked () = List.filter (fun channel -> List.mem channel t.channels) asked in
      let wanted () =
        Result.is_ok (reconcile t) && holds report (now ())
        && (match still_asked () with [] -> false | channels -> on_air channels)
        && Option.fold ~none:true ~some:(fun latest -> hour_of latest <= report.observed) t.latest in
      let+ () =
        if wanted () then
          Regions.record t.env t.reading limits ~endings:t.endings t.pace report ~now ~wanted ~warn:t.warn
            ~publish:(publish t ~changed)
        else Ok () in
      true

let shortest_pause = 15
let longest_pause = 300
let pause ~failures = Float.of_int (Laws.pause shortest_pause longest_pause failures)

(* -- For the channel. -- *)

let current t now = match t.latest with
  | Some { Laws.ed_file = recorded; _ } when holds recorded.report now -> Some recorded
  | Some _ | None -> None

let offer t ~told ~channel ~now ~room =
  (* The settings may have changed since the last refresh. *)
  let wants = match Settings.weather_channels t.settings with
    | Ok channels -> List.mem channel channels
    | Error _ -> false in
  let folder = (Radio_voices.Reading.voices t.reading).folder in
  match current t now with
  | Some { clip; _ } when wants && Clip.may_start clip ~folder ~now ~room ->
    let+ told = told ~until:clip.until in
    if told then None else Some clip
  | Some _ | None -> Ok None

(* -- For a page. -- *)

let about (report : Report.t) =
  [ "observed_at", `Int report.observed; "expires_at", `Int (Report.expires report); "source", `String Report.source ]

let readings t ~channel ~now : Yojson.Safe.t option =
  let read { Regions.report; endings; _ } =
    let audio (reading : Report.reading) =
      List.exists (fun (ending : Regions.ending) -> Int.equal ending.place reading.point.number) endings in
    let reading one = match Report.to_json one with
      | `Assoc fields -> `Assoc (fields @ [ "audio", `Bool (audio one) ])
      | other -> other in
    `Assoc (about report @ [ "readings", `List (List.map reading report.readings) ]) in
  if not (List.mem channel t.channels) then None
  else
    let nothing = `Assoc [ "source", `String Report.source; "readings", `List [] ] in
    Some (Option.fold ~none:nothing ~some:read (current t now))

let playing t ~channel playing ~now =
  if not (List.mem channel t.channels) then None
  else
    let plays { Laws.ed_file = recorded; _ } =
      String.equal (file recorded) (playing : Voice.t :> string) && holds recorded.report now in
    Option.map (fun (edition : edition) -> edition.ed_file) (List.find_opt plays t.cuts)

let endings { Regions.report; lead; endings; _ } : Yojson.Safe.t =
  let ending ({ place; words; file; sound = _ } : Regions.ending) =
    let address = "/voice/" ^ (file :> string) in
    string_of_int place, `Assoc [ "audio_url", `String address; "text", `String words ] in
  `Assoc (about report @ [ "intro", `String lead; "endings", `Assoc (List.map ending endings) ])

let sound { Regions.intro; endings; _ } name =
  let named (ending : Regions.ending) = String.equal (ending.file :> string) name in
  Option.map (fun (ending : Regions.ending) -> intro ^ ending.sound) (List.find_opt named endings)
