open Masc_tui_net
open Masc_tui_store

let dynamic_voice_backend ~io ~clock ~endpoint_ref : Voice_runner.backend =
  let current () =
    Voice_runner.http_and_local_backend ~io ~clock
      ~endpoint:(Atomic.get endpoint_ref)
  in
  {
    Voice_runner.probe = (fun () -> (current ()).probe ());
    record_until_stopped =
      (fun ~device ~stop_signal ~on_level ->
        (current ()).record_until_stopped ~device ~stop_signal ~on_level);
    transcribe = (fun ~audio_path -> (current ()).transcribe ~audio_path);
    cleanup_audio =
      (fun ~audio_path -> (current ()).cleanup_audio ~audio_path);
  }

let msg_of_voice_event = function
  | Voice_runner.Phase_changed Voice_runner.Voice_idle -> Msg.Voice_idle
  | Voice_runner.Phase_changed (Voice_runner.Voice_recording _) ->
      Msg.Voice_started
  | Voice_runner.Phase_changed Voice_runner.Voice_transcribing ->
      Msg.Voice_transcribing
  | Voice_runner.Phase_changed (Voice_runner.Voice_failed reason) ->
      Msg.Voice_failed reason
  | Voice_runner.Level_meter db -> Msg.Voice_level db
  | Voice_runner.Transcript_ready text -> Msg.Voice_transcript text
  | Voice_runner.Capabilities c ->
      Msg.Voice_capabilities
        {
          recorder_available = c.recorder_available;
          recorder_cmd = c.recorder_cmd;
          stt_available = c.stt_available;
        }
  | Voice_runner.Voice_error reason -> Msg.Voice_failed reason

let voice_cmd_of_store = function
  | Cmd.Start_ptt { device } -> Voice_runner.Start_ptt { device }
  | Cmd.Stop_ptt -> Voice_runner.Stop_ptt
  | Cmd.Cancel_ptt -> Voice_runner.Cancel_ptt
  | Cmd.Probe_capabilities -> Voice_runner.Probe_capabilities
