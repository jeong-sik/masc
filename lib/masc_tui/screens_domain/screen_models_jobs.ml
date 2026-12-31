open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

(* As much of [about] as there is room for. Its first words go when they alone
   are too long, and what follows them stays. *)
let named view ?row ?right name about =
  let about =
    List.map (fun words -> [ T.gap 2; T.text Faint (Say.resolve view.lang words) ]) about
  in
  let about =
    (match about with
     | [] | [ _ ] -> shorter about
     | _ :: rest -> shorter about @ shorter rest)
    |> List.map List.concat
  in
  let text =
    roomiest view ?right [ T.gap margin; T.text Bright (Say.resolve view.lang name) ] about
  in
  match row with None -> [ { row = None; text } ] | Some row -> selectable view row text

let said view says =
  List.map
    (fun words -> { row = None; text = T.line [ T.gap margin; T.text Soft words ] })
    (T.wrap ~width:(view.width - margin - 1) (Say.resolve view.lang says))

(* Its steps are those of an order that is on the screen already. *)
let follows view (job : job) =
  let settings = view.settings in
  let order =
    match settings.default_order with
    | None -> []
    | Some order -> [ T.gap 2; T.text Faint order ]
  in
  let words =
    if job.enabled then say view ~ko:"기본 순서를 따릅니다" ~en:"Follows the default order"
    else say view ~ko:"켜면 기본 순서를 따릅니다" ~en:"Follows the default order once on"
  in
  selectable view (Follows_default job.name)
    (T.line ([ T.gap indent; T.text Soft words ] @ order))

let job view columns (job : job) =
  let right =
    if job.enabled then []
    else [ T.text Soft (say view ~ko:"꺼 두었습니다" ~en:"Turned off") ]
  in
  let idle =
    if job.enabled then
      Option.fold ~none:[] ~some:(note view)
        (Models_headline.idle ~clock:view.clock view.settings job)
    else []
  in
  (* One that is off shows them too: turning it on is what sends them its work. *)
  let models =
    match job with
    | { steps = No_steps; _ } -> idle
    | { steps = Followed _; _ } -> follows view job @ idle
    | { steps = Own steps; answers_now; _ } ->
        idle
        @ Screen_models_steps.steps view columns (In_job job.name) ~answers_now
            ~is_awaited:true steps
  in
  named view ~row:(Job job.name) ~right (Models_words.job job.name).name
    (Models_words.about_job job)
  @ models

let seat view columns ({ seat; step; answers_now } as media : media) =
  let { Models_words.name; about } = Models_words.seat seat in
  named view name (Option.to_list about)
  @
  match step with
  | Some step ->
      let row = Models_rows.Step { owner = In_seat seat; step = 0; was = step.spec } in
      Screen_models_steps.alone view columns row ~answers_now step
      @ List.concat_map (note view) (Option.to_list (Models_about.picked view.settings media))
  | None ->
      Models_about.picked view.settings media
      |> Option.map (fun picked -> [ T.gap 2; T.text Faint (Say.resolve view.lang picked) ])
      |> Option.to_list
      |> roomiest view
           [
             T.gap indent;
             T.text Soft (say view ~ko:"정하지 않아 MASC가 고릅니다" ~en:"Not set, so MASC picks one");
           ]
      |> selectable view (Empty_seat seat)

let work view columns (work : Models_rows.work) =
  match work with
  | Internal own -> job view columns own
  | Image_seat media -> seat view columns media

let lines view =
  let columns = Screen_models_steps.columns view in
  let head =
    title view ~ko:"내부 작업" ~en:"Internal jobs"
      ~about:
        ([
           ("MASC가 뒤에서 호출하는 모델입니다.", "What MASC calls behind the scenes.");
           ("Keeper의 응답과는 따로입니다.", "It is apart from the answers of your Keepers.");
         ]
        @
        if Models_rows.all_run view.settings then
          [ ("지금 멈춘 작업은 없습니다.", "No job is stopped right now.") ]
        else [])
  in
  let { Models_rows.waiting; asking; quiet } = Models_rows.jobs view.settings in
  let waiting =
    match Models_headline.waiting waiting with
    | None -> []
    | Some says -> [ said view says ]
  in
  let folded =
    match quiet with
    | [] -> []
    | _ :: _ ->
        let count = List.length quiet in
        let is_open = view.folds.quiet in
        let jobs = if count = 1 then "job" else "jobs" in
        let holds = List.map (Say.resolve view.lang) (Models_about.quiet_jobs view.settings) in
        let line =
          match asking with
          | [] ->
              fold view Quiet_jobs ~is_open ~holds
                ~open_:(say view ~ko:"작업 접기" ~en:"Hide the jobs")
                ~closed:
                  (say view
                     ~ko:(Printf.sprintf "작업 %d개 보기" count)
                     ~en:(Printf.sprintf "Show %d %s" count jobs))
          | _ :: _ ->
              fold view Quiet_jobs ~is_open ~holds
                ~open_:(say view ~ko:"다른 작업 접기" ~en:"Hide the other jobs")
                ~closed:
                  (say view
                     ~ko:(Printf.sprintf "다른 작업 %d개 보기" count)
                     ~en:(Printf.sprintf "Show %d other %s" count jobs))
        in
        line :: (if is_open then List.map (work view columns) quiet else [])
  in
  match waiting @ List.map (work view columns) asking @ folded with
  | [] -> []
  | _ :: _ as works -> head @ between view @ spaced view works
