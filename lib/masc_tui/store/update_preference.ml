open Masc_tui_core
open Masc_tui_protocol

type choice =
  | Theme of Theme.preset
  | Language of Say.lang
  | Board_sort of Wire_board.board_sort

let preview (m : Model.t) = function
  | Theme preset ->
      { m with theme_preset = preset; cli_theme_override = not (Rbac.can_admin m.auth_session) },
      "tui.theme", Wire_config.Pref_theme (Some (Theme.preset_name preset)),
      Theme.preset_label preset
  | Language lang ->
      { m with lang; cli_lang_override = not (Rbac.can_admin m.auth_session) },
      "tui.language", Wire_config.Pref_language lang,
      Say.make ~ko:"한국어" ~en:"English"
  | Board_sort sort ->
      let name = Wire_board.board_sort_to_string sort in
      { m with knowledge = Knowledge_board_store.set_board_sort sort m.knowledge },
      "tui.board_sort", Wire_config.Pref_board_sort name, Say.literal name

let choose ~now choice m =
  let next, key, change, label = preview m choice in
  let config =
    next.config
    |> Config_store.unstage_patch ~full_key:key
    |> Config_store.sync_live_tui_values ~theme_preset:next.theme_preset ~lang:next.lang
         ~board_sort:(Wire_board.board_sort_to_string next.knowledge.board_sort_by)
  in
  let show notice next =
    Model.with_toast ~now ~level:Model.Toast_info (Say.concat ~sep:" · " [ label; notice ]) next
  in
  if not (Rbac.can_admin next.auth_session) then
    show (Say.make ~ko:"이 세션에만 적용됩니다" ~en:"For this session only") { next with config }, []
  else
    let preference_writes, send =
      Preference_writes.choose ~theme:m.theme_preset ~lang:m.lang ~sort:m.knowledge.board_sort_by
        change config.preference_writes
    in
    let next = { next with config = { config with preference_writes } } in
    match send with
    | None -> show (Say.make ~ko:"저장 대기 중" ~en:"Queued to save") next, []
    | Some request ->
        show (Say.make ~ko:"저장 중" ~en:"Saving") next,
        [ Cmd.Http_post { epoch = next.epoch; req = Cmd.Post_tui_preference request } ]
