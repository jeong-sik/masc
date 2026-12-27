module Channels = Radio_store.Channels
module Command = Radio_store.Command
module Config = Radio_station.Config
module Configure = Radio_worker.Configure
module Database = Radio_store.Database
module Json = Yojson.Safe.Util

let ok = function Ok value -> value | Error why -> Alcotest.fail why

let answer = function
  | Ok page -> page
  | Error (Command.Failed why | Command.Refused { reason = why; _ }) -> Alcotest.fail why

let with_station check () =
  let folder = Filename.temp_dir "radio-configure" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () ->
    let state = Filename.concat folder "state" in
    let db = ok (Database.open_ ~state) in
    Fun.protect ~finally:(fun () -> Database.close db) (fun () -> check ~folder db))

let now () = 1_800_000_000.
let fits _ = true
let unexpected_write () = Alcotest.fail "a refused reload started a write"

let no_probe _ ~seconds:_ = Alcotest.fail "unexpected file probe"

let configuration ?music_dir ?(ffprobe = no_probe) active : Configure.t =
  let services = Radio_search.Services.create ~now ~yt_dlp:None
      ~send:(fun _ -> Alcotest.fail "unexpected network request")
      ~apple:(fun () -> None) ~spotify:(fun () -> None) in
  { active = (fun () -> active); spots = (fun ~reload:_ -> Ok None); spotify_toml = None;
    services; library = { seed_file = None; music_dir; ffprobe } }

let original = {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
|}

let open_night db =
  let text value = Otoml.TomlString value in
  let popup = ok (Radio_station.Lineup.pop_up (Otoml.TomlTable
      [ "id", text "night"; "name", text "Night"; "host", text "guest" ])) in
  ok (Database.transaction db (fun writer -> Channels.open_pop_up writer popup ~at:(now ())));
  ok (Channels.on_air db (ok (Config.of_toml original)))

let test_lineup_conflict ~folder:_ db =
  let active = open_night db in
  let config = configuration (Some active) in
  (* The new file is valid by itself. Only the stored pop-up has this id. *)
  let next = ok (Config.of_toml (original ^ {|
[[channels]]
id = "night"
name = "Replacement"
default_host = "newhost"
|})) in
  let load () = Ok next in
  let page = answer (Configure.status config db ~load ~now ~fits) in
  Alcotest.(check string) "the accepted lineup remains visible"
    (ok (Radio_station.Document.revision active)) (Json.member "revision" page |> Json.to_string);
  let channel row = Json.(member "id" row |> to_string, member "dynamic" row |> to_bool) in
  Alcotest.(check (list (pair string bool))) "the stored channel is still a pop-up"
    [ "main", false; "night", true ] (Json.member "channels" page |> Json.to_list |> List.map channel);
  let warning page = Json.member "config_error" page |> Json.to_string_option in
  Alcotest.(check bool) "the operator sees a configuration warning" true
    (Option.fold ~none:false ~some:(fun text -> String.trim text <> "") (warning page));
  (match Configure.status (configuration None) db ~load ~now ~fits with
   | Error (Failed _) -> ()
   | Ok _ | Error (Refused _) -> Alcotest.fail "no lineup was ever accepted");
  (match Configure.reload config db ~load ~now ~fits ~mark_effect:unexpected_write with
   | Error (Refused { code; _ }) -> Alcotest.(check string) "invalid replacement" "invalid_input" code
   | Ok _ | Error (Failed _) -> Alcotest.fail "retained settings cannot authorize reload");
  let load () = Config.of_toml original in
  let restored = answer (Configure.status config db ~load ~now ~fits) in
  Alcotest.(check (option string)) "the warning clears on a compatible read" None (warning restored)

let test_unreadable_records ~folder:_ db =
  let config = configuration (Some (open_night db)) in
  let load () = Config.of_toml original in
  let changed = ok (Database.transaction db (fun writer ->
    Database.change writer "UPDATE dynamic_channels SET panelists_json = 'null'" [])) in
  Alcotest.(check int) "one stored panel is unreadable" 1 changed;
  match Configure.status config db ~load ~now ~fits with
  | Error (Failed _) -> ()
  | Ok _ | Error (Refused _) -> Alcotest.fail "an unreadable channel must fail the status read"

let test_reload_folder ~folder db =
  let load () = Config.of_toml original in
  let reload ?ffprobe music_dir mark_effect =
    let config = configuration ~music_dir ?ffprobe None in
    Configure.reload config db ~load ~now ~fits ~mark_effect in
  let path = Filename.concat folder in
  Unix.symlink "missing" (path "broken");
  Out_channel.with_open_bin (path "regular") (fun _ -> ());
  Unix.symlink "regular" (path "linked-file");
  List.iter (fun name ->
    match reload (path name) unexpected_write with
    | Error (Refused { code; _ }) -> Alcotest.(check string) name "invalid_input" code
    | Ok _ | Error (Failed _) -> Alcotest.fail "unusable root should refuse reload")
    [ "regular"; "broken"; "linked-file" ];
  Unix.mkdir (path "music") 0o700;
  Unix.symlink "music" (path "linked");
  List.iter (fun name ->
    let page = answer (reload (path name) ignore) in
    Alcotest.(check int) name 0 (Json.member "local_tracks" page |> Json.to_int))
    [ "music"; "missing" ];
  (* A link to a populated folder must install its tracks. Treating every
     root link as an empty directory would otherwise also appear to work. *)
  Out_channel.with_open_bin (path "music/track.mp3") (fun _ -> ());
  let duration _ ~seconds:_ = Ok "45" in
  let page = answer (reload ~ffprobe:duration (path "linked") ignore) in
  Alcotest.(check int) "the reply includes the linked track" 1
    (Json.member "local_tracks" page |> Json.to_int);
  let status = answer (Configure.status (configuration None) db ~load ~now ~fits) in
  Alcotest.(check int) "the next status reads it from the catalogue" 1
    (Json.member "tracks" status |> Json.to_int)

let () =
  let case name test = Alcotest.test_case name `Quick (with_station test) in
  Alcotest.run "radio configuration"
    [ "status", [ case "a new file conflicts with a live pop-up" test_lineup_conflict;
                  case "unreadable records stay an error" test_unreadable_records ];
      "reload", [ case "a linked folder adds tracks, an unusable root refuses before writing" test_reload_folder ] ]
