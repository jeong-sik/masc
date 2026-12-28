module Logins = Radio_search.Logins
module Services = Radio_search.Services
module Web = Radio_outside_web

(* Do not carry a previous login across a failed replacement. The station
   log gets the name of the service, never the contents of its file. *)
let login ~warn service path read () =
  match path with
  | None -> None
  | Some file ->
    match read ~file with
    | Ok found -> found
    | Error _ ->
      warn ("Could not read the " ^ service ^ " login");
      None

let create env ~origin ~apple_token ~spotify_toml ~yt_dlp ~warn =
  let mono = Eio.Stdenv.mono_clock env in
  let started = Eio.Time.Mono.now mono in
  let now () = Mtime.Span.to_float_ns (Mtime.span started (Eio.Time.Mono.now mono)) /. 1e9 in
  let apple =
    if Logins.is_visible origin then login ~warn "Apple Music" apple_token (Logins.apple ~origin)
    else fun () -> None in
  let spotify = login ~warn "Spotify" spotify_toml Logins.spotify in
  let yt_dlp = Option.map (Radio_outside_program.run env) yt_dlp in
  let ask = Web.search (Web.send (Eio.Stdenv.clock env)) in
  (* A transport exception can describe a request. Only a finished
     reply, including its HTTP status, belongs to the search. *)
  let send request =
    Result.map_error (fun _ -> "No complete reply from the music service") (ask request) in
  Services.create ~send ~yt_dlp ~now ~apple ~spotify
