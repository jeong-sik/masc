open Masc_tui_core

let toggle_voice ~now (m : Model.t) =
  match m.drafts.voice with
  | Drafts.Voice_off | Drafts.Voice_error _ -> (
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason ->
          (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
      | Rbac.Allowed ->
          let device =
            match Observed.to_option m.config.preferences with
            | Some p -> p.audio_input_device
            | None -> None
          in
          let drafts = Drafts.voice_start_recording ~now m.drafts in
          ({ m with drafts }, [ Cmd.Voice_cmd (Cmd.Start_ptt { device }) ]))
  | Drafts.Voice_recording _ ->
      let drafts = Drafts.voice_set_transcribing m.drafts in
      ({ m with drafts }, [ Cmd.Voice_cmd Cmd.Stop_ptt ])
  | Drafts.Voice_transcribing ->
      let drafts = Drafts.voice_set_off m.drafts in
      ({ m with drafts }, [ Cmd.Voice_cmd Cmd.Cancel_ptt ])
