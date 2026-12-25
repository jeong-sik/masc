module Clip = Radio_bulletins_clip
module Laws = Radio_bulletins_laws
module Reading = Radio_voices.Reading
module Report = Radio_reports.Traffic
module Settings = Radio_reports.Settings
module Spoken = Radio_reports.Spoken

open Result.Syntax

type t = {
  reading : Reading.t;
  settings : string;
  mutable plan : Settings.traffic option;
  mutable latest : Clip.t option;
  mutable asked : (string * int) list;  (** Until when each channel waits, in milliseconds. *)
  mutable next : float;  (** Nobody is asked before this instant. *)
}

type told = channel:string -> since:float -> (bool, string) result

let create reading ~settings = { reading; settings; plan = None; latest = None; asked = []; next = 0. }

let same_plan (one : Settings.traffic option) (other : Settings.traffic option) = match one, other with
  | None, None -> true
  | Some one, Some other -> Int.equal one.interval other.interval && List.equal String.equal one.channels other.channels
  | Some _, None | None, Some _ -> false

(* Nothing that was recorded or asked for with other settings counts. While nobody
   can read them, no channel wants the traffic. *)
let reconcile t =
  let read = Settings.traffic t.settings in
  let plan = Result.value read ~default:None in
  if not (same_plan plan t.plan) then begin
    t.plan <- plan;
    t.latest <- None;
    t.asked <- [];
    t.next <- 0.
  end;
  Result.map ignore read

(* -- For the channel. -- *)

(* Whether the channel gets a report at all, by the settings in use. *)
let due t ~(told : told) ~channel ~now = match t.plan, Settings.traffic t.settings with
  | Some plan, Ok read when same_plan (Some plan) read && List.mem channel plan.channels ->
    Result.map not (told ~channel ~since:(now -. Float.of_int plan.interval))
  | Some _, Ok _ | None, Ok _ | (Some _ | None), Error _ -> Ok false

let current t ~now ~room =
  let folder = (Reading.voices t.reading).folder in
  Option.bind t.latest (fun clip -> if Clip.may_start clip ~folder ~now ~room then Some clip else None)

let offer t ~told ~channel ~now ~room =
  let+ due = due t ~told ~channel ~now in
  if due then current t ~now ~room else None

let longest_wait = 60_000
let milliseconds seconds = int_of_float (Float.max 0. seconds *. 1000.)

let ask t ~told ~channel ~now ~room =
  let+ due = due t ~told ~channel ~now in
  if due && Option.is_none (current t ~now ~room:None) then
    let until = Laws.asks_until longest_wait (milliseconds now) (milliseconds room) in
    t.asked <- (channel, until) :: List.remove_assoc channel t.asked

(* -- When somebody asked. -- *)

let holds_for = 300.
let try_again = 60.

(* A channel for which nobody knows when it had its last report has to wait. *)
let waits t ~(told : told) ~free (plan : Settings.traffic) now =
  let waits channel =
    Laws.asks (milliseconds now) (List.assoc_opt channel t.asked)
    && told ~channel ~since:(now -. Float.of_int plan.interval) = Ok false
    && free channel in
  List.exists waits plan.channels

let record t limits (report : Report.t) ~now ~wanted =
  let words = Report.words report and until = report.checked +. holds_for in
  let whole = int_of_float (Float.floor report.checked) in
  let wanted () = report.checked <= now () && now () < until && wanted () in
  let line : Reading.line =
    { speaker = "station"; words; about = Printf.sprintf "traffic-topis-%d" whole; language = "ko"; timing = Normal } in
  match Reading.read t.reading limits Recorded line ~wanted with
  | Withdrawn, _ -> Ok None
  | Unvoiced, failures ->
    Error (String.concat "; " (List.map (fun (failure : Reading.failure) -> failure.why) failures))
  | Read { file; seconds }, _ ->
    let ({ hour; minute } : Spoken.time) = Spoken.time whole in
    let title = Printf.sprintf "서울 교통 · 서울시 교통정보센터 %02d:%02d 확인" hour minute in
    let clip = { Clip.title; words; file; seconds; from = report.checked; until } in
    Ok (if wanted () && Clip.fits clip ~now:(now ()) ~room:None then Some clip else None)

let refresh t limits ~fetch ~now ~told ~free =
  let* () = reconcile t in
  let began = now () in
  match t.plan with
  | Some plan when began >= t.next ->
    let wanted () =
      Result.is_ok (reconcile t) && same_plan t.plan (Some plan) && waits t ~told ~free plan (now ()) in
    if not (wanted ()) then Ok []
    else begin
      t.next <- began +. try_again;
      let* report = fetch () in
      let+ clip = record t limits report ~now ~wanted in
      match clip with
      | None -> []
      | Some clip ->
        t.latest <- Some clip;
        t.asked <- [];
        plan.channels
    end
  | Some _ | None -> Ok []

let pause t = if Option.is_some t.plan then 2. else 15.
