module FC = Patchbay_first_class

type t = {
  patch : Patchbay_toml.patch_doc;
  cable : Patchbay_signal.cable;
  judge : Patchbay_judges.judge;
  takes : Outside_text_laws.effect_kind list;
}

let source ~keeper_name (jack : FC.out_jack) =
  FC.equal_module_addr jack.owner (FC.Mod_keeper keeper_name)
  && FC.is_tool_source jack.port

let cable_of ~keeper_name ~does (patch : Patchbay_toml.patch_doc) =
  if patch.enabled then
    List.find_opt
      (fun (cable : Patchbay_signal.cable) ->
        source ~keeper_name cable.from_jack
        && Option.fold ~none:true ~some:(Patchbay_signal.selects_effect cable.filter) does)
      patch.cables
    |> Option.map (fun cable -> (patch, cable))
  else None

let judge_of (patch : Patchbay_toml.patch_doc) (cable : Patchbay_signal.cable) =
  Option.bind (FC.tool_judge cable.from_jack) (fun named ->
      List.find_opt
        (fun (judge : Patchbay_judges.judge) -> FC.equal_slug judge.id named)
        patch.judges)

(* [does] is what one call does, or [None] for a call of any kind. *)
let scan ~config_root ~keeper_name ~does =
  let source = source ~keeper_name in
  let target (jack : FC.in_jack) =
    FC.equal_module_addr jack.target (FC.Mod_keeper keeper_name)
    && FC.equal_in_port jack.port FC.In_tool_run
  in
  let concerns ~from_jack ~to_jack ~filter =
    (match filter with
     | Some (Patchbay_signal.Filter_effects _ as selected) ->
         Option.fold ~none:true ~some:(Patchbay_signal.selects_effect selected) does
     | Some
         ( Filter_any | Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_verdict _
         | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ )
     | None ->
         true)
    &&
    (* One tool jack that can be read is enough. Another jack beside an end that
       cannot be read is taken for another cable's typo, which must not hold up
       every Keeper's calls. A tool cable with both ends mistaken is missed when
       one of them still reads as some other jack. *)
    match (from_jack, to_jack) with
    | Some first, Some last -> source first || target last
    | Some first, None -> source first
    | None, Some last -> target last
    | None, None -> true
  in
  Patchbay_toml.scan_for_cable (Patchbay_toml.scan_cables ~config_root) ~concerns
  |> Result.map_error (fun (_ : Patchbay_toml.cable_read_error) -> ())

let may_judge ~config_root ~keeper_name =
  match scan ~config_root ~keeper_name ~does:None with
  | Error () -> true
  | Ok patches -> Option.is_some (List.find_map (cable_of ~keeper_name ~does:None) patches)

let read ~config_root ~keeper_name ~does =
  if not (Outside_text_laws.askable does) then Ok None
  else
    Result.bind
      (scan ~config_root ~keeper_name ~does:(Some does))
      (fun patches ->
        match List.find_map (cable_of ~keeper_name ~does:(Some does)) patches with
        | None -> Ok None
        | Some (patch, cable) ->
            judge_of patch cable
            |> Option.map (fun judge ->
                   Some { patch; cable; judge; takes = Patchbay_signal.tool_effects cable.filter })
            |> Option.to_result ~none:())

let event ~keeper_name ~call_id ~tool_name ~does : Patchbay_signal.trigger_envelope =
  {
    event_id = call_id;
    source = FC.Mod_keeper keeper_name;
    subject_key = call_id;
    fact = Patchbay_signal.Tool_input { tool_name; does };
    refs = [];
    actor = None;
  }
