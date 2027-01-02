(* One executable for the add-on workers this server carries; the first
   argument picks the add-on (add-on OCaml RFC #60623 §3). A release installs
   it beside masc, where a carried host package's command is looked up. *)

let usage = "usage: masc-addon-worker webhook | camera | operator-quiz | signal-triggers | trpg-table | radio-news | radio-audience | \
             candle-appraiser | vst-phrase | music-studio | music-diagnostic | design-studio | theme-studio | mac-apps | madeof | \
             radio-weather | radio-traffic | radio-archive | radio-discover | radio-library | radio-local-voice | radio-research | \
             signal-hub | signal-send | radio-settings | radio-heard | radio-install | radio-controller | radio-patchbay | radio-daily | radio-signal [options]"

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "webhook" ] ->
    Eio_main.run (fun env ->
      Addon_worker.run (Webhook_worker.server ())
        ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
  | "camera" :: arguments ->
    (match Camera_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Camera_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  | "operator-quiz" :: arguments ->
    (match Operator_quiz_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Operator_quiz_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  | "theme-studio" :: arguments ->
    (match Theme_studio_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Theme_studio_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  | "trpg-table" :: arguments ->
    (match Trpg_table_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Trpg_table_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  | "candle-appraiser" :: arguments ->
    (match Candle_appraiser_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Candle_appraiser_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  | [ "vst-phrase" ] ->
    Eio_main.run (fun env ->
      Addon_worker.run (Vst_phrase_worker.server ())
        ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
  | "music-studio" :: arguments ->
    (match Music_studio_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Music_studio_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  (* The editors of Music Studio run this one for what they record. *)
  | "music-diagnostic" :: arguments ->
    exit (Music_studio_worker.diagnostic arguments stdin ~now:(Unix.gettimeofday ()))
  | "design-studio" :: arguments ->
    (match Design_studio_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Design_studio_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  | "mac-apps" :: arguments ->
    (match Mac_apps_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Mac_apps_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  | "madeof" :: arguments ->
    (match Madeof_worker.options_of_args arguments with
     | Ok options -> Eio_main.run (Madeof_worker.run options)
     | Error message -> prerr_endline message; exit 2)
  (* The worker for Mac apps starts this one beside itself. *)
  | [ asked ] when String.equal asked Mac_apps_worker.asks_for_the_keyboard -> Mac_apps_worker.tell_the_keyboard ()
  | [ "signal-triggers" ] ->
    Eio_main.run (fun env ->
      Addon_worker.run (Signal_triggers_worker.server ())
        ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
  (* The operator starts these two beside a signal source. *)
  | "signal-hub" :: arguments -> exit (Eio_main.run (fun env -> Signal_bridge.hub env arguments))
  | "signal-send" :: arguments -> exit (Eio_main.run (fun env -> Signal_bridge.send env arguments))
  (* What a station.toml means, before a radio station reads it. *)
  | "radio-settings" :: arguments ->
    (match Radio_station.Inspect.request_of_args arguments with
     | Error message -> prerr_endline message; exit 2
     | Ok request ->
       (match Radio_station.Inspect.run ~input:stdin request stdout with
        | Ok () -> ()
        | Error message -> prerr_endline message; exit 1))
  (* A radio station starts this one beside itself. *)
  | "radio-heard" :: arguments -> exit (Masc_radio_heard.main arguments)
  | [ "radio-weather"; "--protocol" ] -> print_endline Radio_install.Programs.weather_protocol
  | [ "radio-traffic"; "--protocol" ] -> print_endline Radio_install.Programs.traffic_protocol
  | [ "radio-news"; "--protocol" ] -> print_endline Radio_install.Programs.news_protocol
  | "radio-news" :: "--fetch" :: ids -> exit (Eio_main.run (Masc_radio_reports.News.fetch ids))
  | [ "radio-news"; "--observe"; id ] -> exit (Eio_main.run (Masc_radio_reports.News.observe id))
  | [ "radio-news"; "--observe-article"; id ] ->
    exit (Eio_main.run (Masc_radio_reports.News.observe_article id))
  | [ "radio-news"; "--preview"; id ] -> exit (Eio_main.run (Masc_radio_reports.News.preview id))
  | [ "radio-weather" ] -> exit (Eio_main.run (Masc_radio_reports.supplied Weather))
  | [ "radio-traffic" ] -> exit (Eio_main.run (Masc_radio_reports.supplied Traffic))
  | [ "radio-weather"; "--fetch" ] -> exit (Eio_main.run (Masc_radio_reports.fetch Weather))
  | [ "radio-traffic"; "--fetch" ] -> exit (Eio_main.run (Masc_radio_reports.fetch Traffic))
  | "radio-install" :: arguments -> exit (Eio_main.run (fun env -> Radio_install.main env arguments))
  | "radio-controller" :: arguments -> exit (Eio_main.run (fun env -> Radio_install.Link.main env arguments))
  | "radio-patchbay" :: arguments -> exit (Masc_radio_patchbay.main arguments)
  | "radio-library" :: arguments -> exit (Masc_radio_library.main arguments)
  | [ "radio-local-voice"; "--protocol" ] ->
    print_endline (Yojson.Safe.to_string Radio_voices.Local.protocol)
  | [ "radio-local-voice"; "--data-dir"; directory ] ->
    exit (Eio_main.run (fun env ->
      let input = Eio.Buf_read.of_flow ~max_size:(Radio_voices.Local.maximum_request + 1) (Eio.Stdenv.stdin env) in
      match Eio.Buf_read.take_all input with
      | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
      | request ->
        match Radio_voices.Local.command env ~directory request with
        | Error _ -> 1
        | Ok wave -> Eio.Flow.copy_string wave (Eio.Stdenv.stdout env); 0))
  | [ "radio-daily"; "--protocol" ] -> print_endline (Yojson.Safe.to_string Radio_daily.protocol)
  | [ "radio-daily" ] -> exit (Radio_daily.main ())
  | [ "radio-audience"; "--protocol" ] -> print_endline (Yojson.Safe.to_string Radio_web.Audience.protocol)
  | [ "radio-audience"; "--state"; state; "--station"; station ] ->
    exit (Eio_main.run (fun env ->
      let input = Eio.Buf_read.of_flow ~max_size:(1024 * 1024) (Eio.Stdenv.stdin env) in
      let write line = Eio.Flow.copy_string line (Eio.Stdenv.stdout env) in
      Radio_web.Audience.serve ~input ~write ~state ~station))
  | [ "radio-archive"; "--protocol" ] -> print_endline (Yojson.Safe.to_string Radio_web.Archive.protocol)
  | [ "radio-archive"; "--state"; state ] -> exit (Masc_radio_archive.main state)
  | [ "radio-archive"; "--state"; state; "--notes"; directory ] ->
    exit (Masc_radio_archive.main ~notes:directory state)
  | [ "radio-discover"; "--protocol" ] -> print_endline Radio_install.Programs.discovery_protocol
  | [ "radio-discover"; "--state"; state ] -> exit (Masc_radio_discover.main ~state)
  | [ "radio-research"; "--protocol" ] -> print_endline (Yojson.Safe.to_string Radio_search.Desk.protocol)
  | [ "radio-research"; "--state"; state; "--data"; directory; "--language"; language ] ->
    exit (Masc_radio_research.main ~state ~directory ~language)
  | "radio-signal" :: arguments -> exit (Masc_radio_signal.main arguments)
  | _ -> prerr_endline usage; exit 2
