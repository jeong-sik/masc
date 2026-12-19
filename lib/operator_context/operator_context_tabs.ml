(* See the interface. *)

open Operator_context_ids
module Signal = Operator_context_signal

type tab =
  { streams : Stream_token.Set.t
  ; last_seq : Report_seq.t Signal.Signal_map.t
  ; viewing : Signal.viewing option
  }

(* [Tabs_open] always holds at least one tab, and every tab at least one
   token: [detach] drops a tab with its last token and turns the device to
   [Tabs_closed] with its last tab. *)
type tabs =
  | Tabs_open of { since : float; tabs : tab Tab_id.Map.t }
  | Tabs_closed of { since : float }

type live =
  { tabs : tabs
  ; viewing : Signal.viewing Signal.reading option
  }

type t =
  { server_started_at : float
  ; devices : live Device_id.Map.t
  }

let empty ~server_started_at = { server_started_at; devices = Device_id.Map.empty }

let open_tab_map = function
  | Tabs_open { tabs; since = (_ : float) } -> tabs
  | Tabs_closed { since = (_ : float) } -> Tab_id.Map.empty
;;

(* Visible when any open tab says so, else Hidden. *)
let derived_viewing tabs =
  if Tab_id.Map.exists
       (fun (_ : Tab_id.t) (tab : tab) ->
         match tab.viewing with
         | Some Signal.Visible -> true
         | Some Signal.Hidden | None -> false)
       (open_tab_map tabs)
  then Signal.Visible
  else Signal.Hidden
;;

(* A tab's report or close moved the device's tabs. Before any report there
   is nothing to work out. *)
let rederive live ~now =
  match live.viewing with
  | None -> live
  | Some (last : Signal.viewing Signal.reading) ->
    let value = derived_viewing live.tabs in
    let reading =
      if Signal.equal_viewing last.value value
      then { last with reported_at = Float.max last.reported_at now }
      else { Signal.value; changed_at = now; reported_at = now }
    in
    { live with viewing = Some reading }
;;

let attach t device tab token ~now =
  let live =
    match Device_id.Map.find_opt device t.devices with
    | Some live -> live
    | None -> { tabs = Tabs_closed { since = now }; viewing = None }
  in
  let since, tabs =
    match live.tabs with
    | Tabs_open { since; tabs } -> since, tabs
    | Tabs_closed { since = (_ : float) } -> now, Tab_id.Map.empty
  in
  let entry =
    match Tab_id.Map.find_opt tab tabs with
    | Some entry -> { entry with streams = Stream_token.Set.add token entry.streams }
    | None ->
      { streams = Stream_token.Set.singleton token
      ; last_seq = Signal.Signal_map.empty
      ; viewing = None
      }
  in
  let live = { live with tabs = Tabs_open { since; tabs = Tab_id.Map.add tab entry tabs } } in
  { t with devices = Device_id.Map.add device live t.devices }
;;

let detach t device tab token ~now =
  match Device_id.Map.find_opt device t.devices with
  | None -> t
  | Some live -> (
    match live.tabs with
    | Tabs_closed { since = (_ : float) } -> t
    | Tabs_open { since; tabs } -> (
      match Tab_id.Map.find_opt tab tabs with
      | None -> t
      | Some entry ->
        let streams = Stream_token.Set.remove token entry.streams in
        if not (Stream_token.Set.is_empty streams)
        then (
          let tabs = Tab_id.Map.add tab { entry with streams } tabs in
          { t with devices = Device_id.Map.add device { live with tabs = Tabs_open { since; tabs } } t.devices })
        else (
          let tabs = Tab_id.Map.remove tab tabs in
          let tabs =
            if Tab_id.Map.is_empty tabs then Tabs_closed { since = now } else Tabs_open { since; tabs }
          in
          let live = rederive { live with tabs } ~now in
          { t with devices = Device_id.Map.add device live t.devices })))
;;

type admission =
  | Admitted of t
  | Behind
  | Tab_closed

let open_entry t device tab =
  match Device_id.Map.find_opt device t.devices with
  | None -> None
  | Some live -> (
    match live.tabs with
    | Tabs_closed { since = (_ : float) } -> None
    | Tabs_open { since; tabs } ->
      Option.map (fun entry -> live, since, tabs, entry) (Tab_id.Map.find_opt tab tabs))
;;

let admit_entry entry signal seq =
  match Signal.Signal_map.find_opt signal entry.last_seq with
  | Some last when Report_seq.compare seq last <= 0 -> None
  | Some (_ : Report_seq.t) | None ->
    Some { entry with last_seq = Signal.Signal_map.add signal seq entry.last_seq }
;;

let admit_with t device tab signal seq update =
  match open_entry t device tab with
  | None -> Tab_closed
  | Some (live, since, tabs, entry) -> (
    match admit_entry entry signal seq with
    | None -> Behind
    | Some entry ->
      let entry, finish = update entry in
      let live = finish { live with tabs = Tabs_open { since; tabs = Tab_id.Map.add tab entry tabs } } in
      Admitted { t with devices = Device_id.Map.add device live t.devices })
;;

let admit t device tab signal seq = admit_with t device tab signal seq (fun entry -> entry, Fun.id)

let report_viewing t device tab seq value ~now =
  admit_with t device tab Signal.Viewing seq (fun (entry : tab) ->
    ( { entry with viewing = Some value }
    , fun live ->
        match live.viewing with
        | Some (_ : Signal.viewing Signal.reading) -> rederive live ~now
        | None ->
          { live with
            viewing = Some { Signal.value = derived_viewing live.tabs; changed_at = now; reported_at = now }
          } ))
;;

let restart_viewing t device =
  match Device_id.Map.find_opt device t.devices with
  | None -> t
  | Some live ->
    let tabs =
      match live.tabs with
      | Tabs_closed { since } -> Tabs_closed { since }
      | Tabs_open { since; tabs } ->
        Tabs_open { since; tabs = Tab_id.Map.map (fun (entry : tab) -> { entry with viewing = None }) tabs }
    in
    { t with devices = Device_id.Map.add device { tabs; viewing = None } t.devices }
;;

let forget t device = { t with devices = Device_id.Map.remove device t.devices }

type connection =
  | Open of { since : float }
  | Closed of { since : float }
  | Not_seen_since_start of { server_started_at : float }

let connection t device =
  match Device_id.Map.find_opt device t.devices with
  | None -> Not_seen_since_start { server_started_at = t.server_started_at }
  | Some { tabs = Tabs_open { since; tabs = (_ : tab Tab_id.Map.t) }; viewing = (_ : _ option) } ->
    Open { since }
  | Some { tabs = Tabs_closed { since }; viewing = (_ : _ option) } -> Closed { since }
;;

let open_tabs t device =
  match Device_id.Map.find_opt device t.devices with
  | None -> 0
  | Some live -> Tab_id.Map.cardinal (open_tab_map live.tabs)
;;

let viewing t device ~viewing_on =
  if not viewing_on
  then Signal.Off
  else (
    match Device_id.Map.find_opt device t.devices with
    | None | Some { viewing = None; tabs = (_ : tabs) } -> Signal.Waiting
    | Some { viewing = Some reading; tabs = (_ : tabs) } -> Signal.Reported reading)
;;
