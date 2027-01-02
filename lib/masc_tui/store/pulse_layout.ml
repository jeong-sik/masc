open Masc_tui_core
open Masc_tui_protocol
module Layout = Masc_tui_ui.Layout

type cards = {
  hero : Rect.t;
  runtime_strip : Rect.t;
  attention : Rect.t;
  companies : Rect.t;
  goals : Rect.t;
  world : Rect.t;
  reliability : Rect.t;
}

let live_failing_keepers_of_groups (groups : Keeper_companies.company_group list) =
  List.concat_map
    (fun (g : Keeper_companies.company_group) ->
      List.filter
        (fun (k : Wire_keepers_roster.keeper_summary) ->
          match k.health with
          | Wire_keepers_roster.Keeper_failing -> true
          | Wire_keepers_roster.Keeper_healthy
          | Wire_keepers_roster.Keeper_working
          | Wire_keepers_roster.Keeper_idle
          | Wire_keepers_roster.Keeper_degraded
          | Wire_keepers_roster.Keeper_recovering
          | Wire_keepers_roster.Keeper_paused
          | Wire_keepers_roster.Keeper_offline
          | Wire_keepers_roster.Keeper_booting ->
              false)
        g.keepers)
    groups

let resting_keepers_of_groups ~(fleet : Fleet_state.t)
    (groups : Keeper_companies.company_group list) =
  List.concat_map
    (fun (g : Keeper_companies.company_group) ->
      List.filter
        (fun (k : Wire_keepers_roster.keeper_summary) ->
          Option.is_some (Fleet_roster.path_rest_for ~keeper:k fleet))
        g.keepers)
    groups

let has_runtime_strip (m : Model.t) =
  match Observed.to_option m.runtime.usage_windows with
  | Some { accounts = _ :: _; _ } -> true
  | Some { accounts = []; _ } | None -> false

let attention_height (m : Model.t) ~max_rows =
  let n = Attention.count m.attention in
  if n = 0 then 1 else Int.min max_rows (Int.max 4 (n + 2))

let companies_height ~bp (m : Model.t) groups =
  let n = Int.max 1 (List.length groups) in
  let has_fail_banner =
    live_failing_keepers_of_groups groups <> []
    || resting_keepers_of_groups ~fleet:m.fleet groups <> []
    || m.fleet.unreadable_keepers <> []
  in
  let fail_rows = if has_fail_banner then 1 else 0 in
  match bp with
  | Layout.Compact | Layout.Micro ->
      (* 2 card borders + 1 table header + optional 1-row live fault banner *)
      Layout.adaptive_list_height ~items:n ~overhead:(3 + fail_rows) ~min_h:6
        ~max_h:(9 + fail_rows) ()
  | Layout.Wide | Layout.Standard ->
      (* 2 card borders + 1 table header + 1 hairline sep + optional 1-row live fault banner *)
      Layout.adaptive_list_height ~items:n ~overhead:(4 + fail_rows) ~min_h:8
        ~max_h:(12 + fail_rows) ()

let card_rects ~bp ~groups (m : Model.t) (rect : Rect.t) =
  let gap_x = Layout.card_gap_x bp in
  let gap_y = Layout.card_gap_y bp in
  (* Pulse has no sub-tab bar: add a subtle 1-row top breathing cushion on
     Wide/Standard when height permits so the Hero Band never hugs row 0. *)
  let work_r =
    match bp with
    | Layout.Wide | Layout.Standard when rect.h >= 24 ->
        Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(rect.h - 1)
    | Layout.Wide | Layout.Standard | Layout.Compact | Layout.Micro -> rect
  in
  let hero_h =
    match bp with
    | Layout.Wide | Layout.Standard -> Int.min 4 work_r.h
    | Layout.Compact | Layout.Micro -> Int.min 3 work_r.h
  in
  let hero, below_hero = Rect.split_v work_r ~top_h:hero_h in
  let show_rt_strip =
    has_runtime_strip m
    &&
    match bp with
    | Layout.Wide | Layout.Standard -> below_hero.h >= 24 && below_hero.w >= 80
    | Layout.Compact | Layout.Micro -> false
  in
  let runtime_strip, after_strip =
    if show_rt_strip then
      let top_gap = if gap_y > 0 then 1 else 0 in
      let used = top_gap + 1 in
      ( Rect.make ~x:below_hero.x ~y:(below_hero.y + top_gap) ~w:below_hero.w
          ~h:1
      , Rect.make ~x:below_hero.x ~y:(below_hero.y + used) ~w:below_hero.w
          ~h:(Int.max 0 (below_hero.h - used)) )
    else (Rect.empty, below_hero)
  in
  let main_r =
    if gap_y > 0 && after_strip.h > gap_y + 4 then
      Rect.make ~x:after_strip.x ~y:(after_strip.y + gap_y) ~w:after_strip.w
        ~h:(after_strip.h - gap_y)
    else after_strip
  in
  let comp_h = companies_height ~bp m groups in
  let attention, companies, goals, world, reliability =
    match bp with
    | Layout.Wide | Layout.Standard -> (
        let cols_r =
          Layout.split_h ~gap:gap_x main_r
            [
              Layout.Ratio
                (Sidebar_layout.effective_split_ratio_for_width ~total_w:main_r.w
                   ~base:0.46 m);
              Layout.Flex 1;
            ]
        in
        match cols_r with
        | [ left_col; right_col ] -> (
            let attn_h =
              attention_height m
                ~max_rows:(if Layout.equal_breakpoint bp Layout.Wide then 7 else 5)
            in
            let left_rows =
              Layout.split_v ~gap:gap_y left_col
                [
                  Layout.Fixed attn_h;
                  Layout.Min_max
                    {
                      min = Int.min comp_h 7;
                      max = comp_h;
                      weight = 2;
                    };
                  Layout.Flex 1;
                ]
            in
            let world_r, reliability_r =
              if right_col.h >= 12 then
                match
                  Layout.split_v ~gap:gap_y right_col
                    [
                      Layout.Flex 3;
                      Layout.Min_max { min = 6; max = 10; weight = 1 };
                    ]
                with
                | [ w_r; rel_r ] -> (w_r, rel_r)
                | _ -> (right_col, Rect.empty)
              else (right_col, Rect.empty)
            in
            match left_rows with
            | [ attn_r; comp_r; goals_r ] ->
                (attn_r, comp_r, goals_r, world_r, reliability_r)
            | _ -> (Rect.empty, Rect.empty, Rect.empty, world_r, reliability_r))
        | _ -> (Rect.empty, Rect.empty, Rect.empty, Rect.empty, Rect.empty))
    | Layout.Compact | Layout.Micro -> (
        let attn_h = attention_height m ~max_rows:4 in
        let split_stack area =
          Layout.split_v ~gap:0 area
            [
              Layout.Fixed attn_h;
              Layout.Min_max { min = 6; max = comp_h; weight = 2 };
              Layout.Min_max { min = 4; max = 5; weight = 1 };
              Layout.Flex 2;
            ]
        in
        match split_stack main_r with
        | [ a_r; c_r; g_r; w_r ] ->
            if w_r.h >= 9 then
              let rel_h = Int.min 6 (w_r.h / 2) in
              let top_h = Int.max 0 (w_r.h - rel_h) in
              let world_r, reliability_r = Rect.split_v w_r ~top_h in
              (a_r, c_r, g_r, world_r, reliability_r)
            else if w_r.h >= 4 then
              let world_r, reliability_r =
                Rect.split_v w_r ~top_h:(w_r.h - 1)
              in
              (a_r, c_r, g_r, world_r, reliability_r)
            else if main_r.h >= 2 then (
              (* Micro / tight Compact fallback: reserve 1 dedicated bottom row
                 for the tier-separated Reliability Scorecard strip so measured
                 pass rates, unmeasured (—), UNAVAILABLE, failed state, and
                 safety violations remain visible even at 40x12. *)
              let main_cards_r, rel_r =
                Rect.split_v main_r ~top_h:(main_r.h - 1)
              in
              match split_stack main_cards_r with
              | [ a2; c2; g2; w2 ] -> (a2, c2, g2, w2, rel_r)
              | _ -> (a_r, c_r, g_r, w_r, rel_r))
            else (a_r, c_r, g_r, w_r, Rect.empty)
        | _ -> (Rect.empty, Rect.empty, Rect.empty, Rect.empty, Rect.empty))
  in
  { hero; runtime_strip; attention; companies; goals; world; reliability }
