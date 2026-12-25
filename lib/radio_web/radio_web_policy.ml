module File = Radio_station.File

(* A change of the text, the owner or the rights gives the file or its folder
   another one. *)
type stamp = { file : Unix.stats; folder : int * int * int }

type t = { path : string option; mutable stamp : stamp option; mutable token : string option }

let create ~apple_token = { path = apple_token; stamp = None; token = None }

let most_token = 8192
let least_part = 8

(* Three parts of a signed token. *)
let is_token text =
  let whole part = String.length part >= least_part && String.for_all Radio_station.Text.key_character part in
  let parts = String.split_on_char '.' text in
  List.length parts = 3 && List.for_all whole parts

let stamp path =
  match Unix.lstat path, Unix.lstat (Filename.dirname path) with
  | file, folder ->
    Some { file = { file with st_atime = 0. }; folder = folder.st_ino, folder.st_perm, folder.st_uid }
  | exception Unix.Unix_error _ -> None

let read path =
  match File.secret path ~most:most_token with
  | Ok (Some text) when is_token (String.trim text) -> Some (String.trim text)
  | Ok (Some _ | None) | Error _ -> None

let apple_token t =
  Option.iter
    (fun path ->
       let now = stamp path in
       if now <> t.stamp then begin
         t.token <- Option.bind now (fun _ -> read path);
         t.stamp <- now
       end) t.path;
  t.token

let own = "'self'"
let apple = [ "https://*.apple.com"; "https://*.mzstatic.com" ]

let sources ~with_apple =
  let more sources = if with_apple then sources else [] in
  [ "default-src", [ own ];
    "script-src",
    [ own; "https://www.youtube.com"; "https://s.ytimg.com"; "https://w.soundcloud.com/player/api.js";
      "https://open.spotify.com/embed/iframe-api/v1"; "https://open.spotifycdn.com";
      "https://embed-cdn.spotifycdn.com" ]
    @ more [ "https://js-cdn.music.apple.com" ];
    "frame-src",
    [ "https://www.youtube.com"; "https://www.youtube-nocookie.com"; "https://open.spotify.com";
      (if with_apple then "https://*.music.apple.com" else "https://embed.music.apple.com");
      "https://w.soundcloud.com" ];
    "img-src", [ own; "data:"; "https://i.ytimg.com"; "https://i.scdn.co"; "https://*.mzstatic.com" ];
    "media-src", [ own; "blob:" ] @ more apple;
    "connect-src", own :: more apple ]
  @ more [ "worker-src", [ own; "blob:" ] ]
  @ [ "style-src", [ own ]; "object-src", [ "'none'" ]; "base-uri", [ "'none'" ]; "frame-ancestors", [ "'none'" ] ]

let headers t =
  let rule (what, from) = String.concat " " (what :: from) in
  let rules = List.map rule (sources ~with_apple:(Option.is_some (apple_token t))) in
  [ "Content-Security-Policy", String.concat "; " rules;
    "X-Content-Type-Options", "nosniff"; "X-Frame-Options", "DENY";
    "Referrer-Policy", "strict-origin-when-cross-origin"; "Cross-Origin-Resource-Policy", "same-origin";
    "Cache-Control", "no-store" ]
