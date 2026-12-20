open Masc_tui_core
open Masc_tui_protocol

type 'a slot = { observed : 'a Observed.t; settled : Clock.Mono.t option }
type t =
  { catalog : Wire_runtime.tools_dashboard_snapshot slot
  ; requested : string option
  ; notice : Clock.Mono.t option
  ; surface : (string * Wire_runtime.effective_keeper_surface slot) option
  }

let missing = {observed = Observed.unreported; settled = None}
let empty = {catalog = missing; requested = None; notice = None; surface = None}

let catalog t = t.catalog.observed

let surface_slot keeper t =
  match t.surface with
  | Some (name, slot) when String.equal name keeper -> slot
  | Some _ | None -> missing

let surface ~keeper t = (surface_slot keeper t).observed

let current_surface t =
  match t.surface with None -> Observed.unreported | Some (_, slot) -> slot.observed

let summaries t =
  match Observed.to_option (catalog t) with
  | None -> None, None
  | Some snapshot -> snapshot.volume_gc_summary, snapshot.keeper_cleanup_summary

let invalidate ~now t =
  (* Usage notices do not grant access. Manual refresh and session
     changes can still admit a new read. *)
  let stale slot =
    match slot.observed with
    | Observed.Failed {retryable = false; _} -> slot
    | Failed _ | Loading _ | Value _ | Absent | Unreported ->
        {slot with observed = Observed.invalidate slot.observed}
  in
  { t with notice = Some now; catalog = stale t.catalog
  ; surface = Option.map (fun (name, slot) -> name, stale slot) t.surface }

let select ~keeper t =
  match keeper, t.surface with
  | Some name, Some (held, _) when not (String.equal name held) -> {t with surface = None}
  | None, Some _ -> {t with surface = None}
  | Some _, Some _ | _, None -> t

let reserve ~keeper ~read t =
  let start =
    if Option.equal String.equal keeper t.requested then Observed.reserve
    else Observed.supersede
  in
  let catalog = {t.catalog with observed = start read t.catalog.observed} in
  let surface =
    match keeper with
    | None -> t.surface
    | Some name ->
      let slot = surface_slot name t in
      Some (name, {slot with observed = Observed.reserve read slot.observed})
  in
  { t with catalog; requested = keeper; surface }

let accepts started_at slot =
  let open Observed in
  not (Option.exists (fun time -> Clock.Mono.compare time started_at >= 0) slot.settled)
  && match slot.observed with
     | Loading read | Value {reading = Reading read; _} ->
       Clock.Mono.compare started_at read.since_ns >= 0
     | Value {reading = Idle | Read_failed _; _} | Absent | Unreported | Failed _ -> true

let receive ~keeper ~selected ~started_at ~observed_at result t =
  let settle slot ~protected get =
    if not (accepts started_at slot) then slot
    else
      let observed =
        match result with
        | Error (failure, `Denied) when protected ->
          Observed.settle (Observed.answer_failed failure) Observed.unreported
        | Error (_, `Denied) ->
          (* Keeper authorization precedes the common read on the server.
             Its refusal says nothing about a previous catalog value. *)
          let answer = match slot.observed with
            | Value {data; observed_at; freshness = Fresh; _} ->
                Observed.answer ~observed_at data
            | Value {freshness = Stale; _} | Absent | Unreported | Loading _ | Failed _ ->
                Observed.answer_not_ready
          in
          Observed.settle answer slot.observed
        | Error (failure, `Failure) ->
          Observed.settle (Observed.answer_failed failure) slot.observed
        | Ok snapshot ->
          let answer = match get snapshot with
            | Some value -> Observed.answer ~observed_at value
            | None -> Observed.answer_not_ready
          in
          Observed.settle answer slot.observed
      in
      let observed =
        if not (Observed.is_failed observed)
           && Option.exists (fun at -> Clock.Mono.compare at started_at > 0) t.notice
        then Observed.invalidate observed else observed
      in
      {observed; settled = Some started_at}
  in
  let catalog = settle t.catalog ~protected:(Option.is_none keeper)
      (fun (snapshot : Wire_runtime.tools_dashboard_snapshot) ->
        if snapshot.is_warming then None
        else Some {snapshot with effective_keeper_surface = None})
  in
  let surface =
    let set name slot get =
      let next = settle slot ~protected:true get in
      if next == slot then t.surface else Some (name, next)
    in
    match keeper, selected, result with
    | None, _, Error (_, `Denied) -> (
      match t.surface with
      | None -> None
      | Some (name, slot) -> set name slot (fun _ -> None))
    | Some name, Some active, _ when String.equal name active ->
      set name (surface_slot name t) (fun snapshot ->
        match snapshot.effective_keeper_surface with
        | Some (Keeper_surface_available { keeper_name; _ }
              | Keeper_surface_unavailable { keeper_name; _ }) ->
          if String.equal name keeper_name then snapshot.effective_keeper_surface else None
        | None -> None)
    | None, _, (Ok _ | Error (_, `Failure)) | Some _, _, _ -> t.surface
  in
  if t.catalog == catalog && t.surface == surface then t
  else
    let requested = if t.catalog == catalog then t.requested else keeper in
    {t with catalog; requested; surface}
