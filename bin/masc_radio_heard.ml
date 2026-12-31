(* What a station hears of the programmes of others: masc-addon-worker
   radio-heard. The station starts it and asks it one line at a time
   (Radio_heard.Wire). *)

open Cmdliner
module Address = Radio_outside.Address
module Podcast = Radio_heard.Podcast
module Sound = Radio_heard.Sound

let feed_seconds = 30.

(* The five feeds that the design names have at most 3.6 MB. *)
let most_feed_bytes = 8 * 1024 * 1024
let sound_seconds = 300.

(* 320 kbit/s, the most an MP3 file has. Before it stands a tag that may hold
   pictures: 2.8 MB in one of the five. *)
let bytes_a_minute = 60 * 40_000
let most_tag_bytes = 4 * 1024 * 1024

let tools env ~state ~ffmpeg ~masc =
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  let now () = Float.to_int (Eio.Time.now clock) in
  let newest address =
    Result.bind (Address.whole ~net ~clock ~seconds:feed_seconds ~most:most_feed_bytes address) (fun (feed : Address.arrived) ->
      let now = now () in
      (* It reads without a pause, and the station may ask something meanwhile. *)
      Eio.Domain_manager.run_raw (Eio.Stdenv.domain_mgr env) (fun () -> Podcast.newest ~now feed.reply.body)) in
  let sound ~minutes address =
    let bytes = (minutes * bytes_a_minute) + most_tag_bytes in
    Result.bind (Address.beginning ~net ~clock ~seconds:sound_seconds ~bytes address)
      (Sound.cut env ~folder:state ~ffmpeg ~minutes) in
  { Radio_heard.Listen.now; newest; sound; transcribe = Sound.transcribe env ~folder:state ~masc }

let run settings state ffmpeg program base_path port =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        let settings () = Radio_heard.Programmes.read settings in
        let tools = tools env ~state ~ffmpeg ~masc:{ Sound.program; base_path; port } in
        let chosen = Radio_heard.Service.chosen (settings ()) in
        match Radio_heard.Records.open_ ~state ~now:(tools.now ()) ~chosen with
        | Error reason -> prerr_endline reason; 1
        | Ok records ->
          Fun.protect ~finally:(fun () -> Radio_heard.Records.close records) (fun () ->
            Radio_heard.Service.serve ~clock:(Eio.Stdenv.clock env) ~tools ~settings ~records
              ~input:(Eio.Stdenv.stdin env) ~output:(Eio.Stdenv.stdout env);
            0))))

let command =
  let folder name doc = Arg.(required & opt (some dir) None & info [ name ] ~docv:"DIR" ~doc) in
  let settings = folder "settings" "Folder with the station's settings. heard-programmes.toml is read there." in
  let state = folder "state" "Folder of the station's records. heard.sqlite3 is kept there." in
  let program name doc = Arg.(value & opt string name & info [ name ] ~docv:"PROGRAM" ~doc) in
  let ffmpeg = program "ffmpeg" "Cuts the recordings." in
  let masc = program "masc" "Has the recordings transcribed." in
  let base_path = folder "base-path" "Workspace whose server transcribes." in
  let port = Arg.(value & opt (some int) None & info [ "port" ] ~docv:"PORT" ~doc:"Port of that server.") in
  Cmd.v (Cmd.info "radio-heard" ~doc:"Listen to the podcasts that a radio station's settings name.")
    Term.(const run $ settings $ state $ ffmpeg $ masc $ base_path $ port)

let main arguments = Cmd.eval' ~argv:(Array.of_list ("radio-heard" :: arguments)) command
