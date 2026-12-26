(* A change of the text, the owner or the rights gives the file or its folder
   another one. *)
type stamp = { file : Unix.stats; folder : int * int * int }

type t = { path : string option; mutable stamp : stamp option; mutable token : string option }

let create ~apple_token = { path = apple_token; stamp = None; token = None }

let stamp path =
  match Unix.lstat path, Unix.lstat (Filename.dirname path) with
  | file, folder ->
    Some { file = { file with st_atime = 0. }; folder = folder.st_ino, folder.st_perm, folder.st_uid }
  | exception Unix.Unix_error _ -> None

(* An absent or rejected credential leaves the player disabled. Never put
   details of the file or the credential into an HTTP answer. *)
let read file =
  match Radio_search.Logins.apple_token ~file with
  | Ok token -> token
  | Error _ -> None

let same_stamp previous current = previous.file = current.file && previous.folder = current.folder

let apple_token t =
  Option.iter
    (fun path ->
       let now = stamp path in
       if not (Option.equal same_stamp now t.stamp) then begin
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
