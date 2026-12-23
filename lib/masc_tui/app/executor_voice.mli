(** Connects voice input to the executor: the backend, its commands, and the messages its events become. *)

val dynamic_voice_backend : io:Masc_tui_net.Io_domain.t -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> endpoint_ref:Masc_tui_net.Http_client.endpoint Atomic.t -> Masc_tui_net.Voice_runner.backend

val msg_of_voice_event : Masc_tui_net.Voice_runner.event -> Masc_tui_store.Msg.voice_event

val voice_cmd_of_store : Masc_tui_store.Cmd.voice_cmd -> Masc_tui_net.Voice_runner.command
