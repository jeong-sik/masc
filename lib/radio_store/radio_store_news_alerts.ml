module Clock = Radio_store_clock
module Database = Radio_store_database
module Fields = Radio_store_fields
module Kinds = Radio_signals_laws
module Laws = Radio_recipients_laws
module News = Radio_news_laws
module Signal = Radio_store_signal
module Signals = Radio_store_signals
module Story = Radio_store_story

open Result.Syntax

let key item recipient = "news:" ^ item ^ ":" ^ recipient

let desk ~outputs member =
  let+ line = Radio_station.Text.port "desk" member in
  Kinds.using_line (fun name -> List.is_empty outputs || List.mem name outputs) line Signal.cue

let mic ~outputs host = Signal.presenter_line ~outputs From_wire (Some host)

let tell writer (story : Story.kept) ~outputs ~at told ~presenter who =
  if not (Laws.first_copy (String.equal who story.author) (List.mem who told)) then Ok told
  else
    let* binding = if presenter then mic ~outputs who else desk ~outputs who in
    let tools, role = if presenter then [ `String "radio_newsroom"; `String "radio_speak" ], []
      else [ `String "radio_newsroom" ], [ "desk", `Bool true ] in
    let payload =
      [ "recipient", `String who ] @ role @
      [ "item_id", `String story.id; "channel", `String story.channel;
        "kind", `String (Story.kind_to_string story.kind); "author", `String story.author;
        "title", `String story.title; "priority", `Int story.priority; "tools", `List tools ] in
    let+ (_ : Signals.posted) = Signals.post writer ~binding Newsroom_brief payload
        ~key:(key story.id who) ~returns:(fun _ -> None) ~at () in
    who :: told

let add writer (ctx : Clock.context) ~outputs ~kind ~author ~title ~body ?spoken ~priority () =
  let channel = ctx.place.channel and at = ctx.at in
  if not channel.air.ch_enabled then Error "this news channel is disabled"
  else
    let* story = Story.add writer ~channel:channel.id ~kind ~author ~title ~body ?spoken ~priority ~at () in
    let deliver = tell writer story ~outputs ~at in
    let* first = match ctx.place.presenter with
      | None -> Ok []
      | Some host -> deliver [] ~presenter:true host in
    let rec editors told = function
      | [] -> Ok (story, List.rev told)
      | member :: rest ->
        let* told = deliver told ~presenter:false member in
        editors told rest in
    editors first ctx.station.newsroom

(* A named recipient must still own the same role. The two roles can
   share a fallback wire, so matching just the wire loses information. *)
let address (notice : Signal.kept) =
  let fields = notice.payload in
  let optional read field =
    if List.mem_assoc field fields then Result.map Option.some (Fields.need read field fields)
    else Ok None in
  match optional Fields.as_text "recipient", optional Fields.as_choice "desk" with
  | Ok (Some who), Ok role when not (String.equal who "") ->
    let who_at = if Option.value ~default:false role then Laws.At_desk else Laws.At_mic in
    Some (who_at, Some who)
  | Ok None, Ok (None | Some false) -> Some (Laws.Unnamed, None)
  | (Ok _ | Error _), (Ok _ | Error _) -> None

let matches (ctx : Clock.context) (notice : Signal.kept) ~outputs recipient =
  let same line who =
    if Option.fold ~none:true ~some:(String.equal who) recipient then
      let+ binding = line ~outputs who in
      String.equal binding notice.binding
    else Ok false in
  let* presenter = match ctx.place.presenter with
    | Some host -> same mic host
    | None -> Ok false in
  let+ members = Masc_result_list.map (same desk) ctx.station.newsroom in
  presenter, List.exists Fun.id members

let check db (ctx : Clock.context) (notice : Signal.kept) ~outputs =
  let fields = notice.payload and channel = ctx.place.channel in
  if notice.signal.sg_call.cl_kind <> Kinds.Newsroom_brief || Option.is_some notice.back ||
     not channel.air.ch_enabled || List.mem_assoc "source" fields ||
     Signal.text_in fields "channel" <> Some channel.id
  then Ok Laws.Retire
  else
    match Signal.text_in fields "item_id", address notice with
    | Some id, Some (role, recipient) ->
      let* known = Story.find db id in
      (match known with
       | Some item when String.equal item.channel channel.id && Option.is_none item.source ->
         let current = Story.now ~at:ctx.at ~feeds:None item in
         let* same = match recipient with
           | None -> Ok true
           | Some who ->
             let+ sent = Signal.id ~binding:notice.binding Newsroom_brief ~key:(key id who) in
             String.equal sent notice.id && Laws.first_copy (String.equal who item.author) false in
         let+ mic, desk = matches ctx notice ~outputs recipient in
         Laws.story_for role (same && News.undecided current.state) mic desk (String.equal notice.binding Signal.cue)
       | Some _ | None -> Ok Laws.Retire)
    | None, _ | Some _, None -> Ok Laws.Retire
