module Laws = Radio_voices_laws
module Digest = Digestif.SHA256

type fingerprint = Digest.t
type key = { fingerprint : fingerprint; generation : int }
let fingerprint secret = Digest.digest_string secret
let equal_key a b = a.generation = b.generation && Digest.equal a.fingerprint b.fingerprint

type detail = Invalid_key | Quota | Voice_not_found | Unspecified

type issue =
  | Http of int * detail
  | Websocket of int option
  | Timeout
  | Connection
  | Invalid_audio
  | Processing
  | Unavailable
  | No_voice

let status_code status body =
  let member name : Yojson.Safe.t -> Yojson.Safe.t = function
    | `Assoc fields -> Option.value ~default:`Null (List.assoc_opt name fields)
    | `List _ | `Null | `String _ | `Float _ | `Bool _ | `Int _ | `Intlit _ -> `Null in
  match Addon_records.Json.of_string body with
  | Error _ -> Unspecified
  | Ok value ->
    match value |> member "detail" |> member "status" with
    | `String "invalid_api_key" when status = 401 -> Invalid_key
    | `String "quota_exceeded" when status <> 404 -> Quota
    | `String "voice_not_found" -> Voice_not_found
    | `Assoc _ | `List _ | `Null | `String _ | `Float _ | `Bool _ | `Int _ | `Intlit _ -> Unspecified

let http status body =
  let detail =
    if List.mem status [400; 401; 403; 404] && String.length body <= 4096
    then status_code status body
    else Unspecified in
  Http (status, detail)

type credential = Untested | Accepted | Rejected | Unconfirmed
type entry = { success : float option; failure : (float * issue) option }
type recording = { at : float; requested : Laws.reader; used : Laws.reader; fallback : bool }
type t = {
  now : unit -> float;
  lock : Mutex.t;
  mutable active : key option;
  mutable credential : credential;
  entries : (Laws.reader, entry) Hashtbl.t;
  mutable latest : recording option;
}

let create ~now =
  { now; lock = Mutex.create (); active = None; credential = Untested;
    entries = Hashtbl.create 7; latest = None }

let same t key = Option.exists (equal_key key) t.active

let is_current t key = Mutex.protect t.lock (fun () -> same t key)

let activate t fingerprint =
  Mutex.protect t.lock (fun () ->
    match t.active with
    | Some current when Digest.equal current.fingerprint fingerprint -> current
    | (Some _ | None) as previous ->
      let generation = match previous with None -> 0 | Some key -> key.generation + 1 in
      let key = { fingerprint; generation } in
      t.active <- Some key;
      t.credential <- Untested;
      key)

let admit t key =
  Mutex.protect t.lock (fun () -> same t key && t.credential <> Rejected)

let accepted t key =
  Mutex.protect t.lock (fun () ->
    if same t key && t.credential <> Rejected then t.credential <- Accepted)

let entry t reader =
  Option.value ~default:{ success = None; failure = None } (Hashtbl.find_opt t.entries reader)

let failed ?key t reader issue =
  let at = t.now () in
  Mutex.protect t.lock (fun () ->
    if Option.exists (fun saved -> not (same t saved)) key then () else (
      if Option.is_some key && t.credential <> Rejected then (
        match issue with
        | Http (status, detail) ->
          if status = 401 then
            t.credential <- (match detail with
              | Invalid_key -> Rejected
              | Unspecified | Quota | Voice_not_found -> Unconfirmed)
        | Websocket _ | Timeout | Connection | Invalid_audio | Processing | Unavailable | No_voice -> ());
      Hashtbl.replace t.entries reader { (entry t reader) with failure = Some (at, issue) }))

let rendered t ~requested ~used ~alternate =
  let at = t.now () in
  Mutex.protect t.lock (fun () ->
    t.latest <- Some { at; requested; used; fallback = alternate || requested <> used };
    Hashtbl.replace t.entries used { (entry t used) with success = Some at })

let engine : Laws.reader -> string = function
  | R_paid -> "elevenlabs" | R_flash -> "flash" | R_turbo -> "turbo" | R_masc -> "runtime"
  | R_preset -> "supertonic" | R_engine -> "local" | R_system -> "system"

let reason = function
  | Http (_, Invalid_key) -> "invalid_api_key"
  | Http (_, Quota) -> "quota_exceeded"
  | Http (_, Voice_not_found) | No_voice -> "voice_not_found"
  | Http (_, Unspecified) -> "http"
  | Websocket _ -> "websocket"
  | Timeout -> "timeout"
  | Connection -> "connection"
  | Invalid_audio -> "invalid_audio"
  | Processing -> "local_processing"
  | Unavailable -> "unavailable"

let failure_json (at, issue) : Yojson.Safe.t =
  let http_status, close_code = match issue with
    | Http (status, _) when status >= 100 && status < 600 -> `Int status, `Null
    | Websocket (Some code) when code >= 1000 && code < 5000 -> `Null, `Int code
    | Http _ | Websocket _ | Timeout | Connection | Invalid_audio | Processing | Unavailable | No_voice ->
        `Null, `Null in
  `Assoc [ "at", `Float at; "reason", `String (reason issue);
           "http_status", http_status; "ws_close_code", close_code ]

let nullable f = function None -> `Null | Some value -> f value

let snapshot t key : Yojson.Safe.t =
  let credential, latest, entries = Mutex.protect t.lock (fun () ->
    let state = match key with
      | None -> "missing"
      | Some id when not (Option.exists (fun k -> Digest.equal k.fingerprint id) t.active) -> "untested"
      | Some _ -> (match t.credential with
          | Untested -> "untested" | Accepted -> "accepted" | Rejected -> "rejected"
          | Unconfirmed -> "unconfirmed") in
    state, t.latest, Hashtbl.fold (fun by e acc -> (engine by, e) :: acc) t.entries []) in
  let recording { at; requested; used; fallback } =
    `Assoc [ "at", `Float at; "requested", `String (engine requested); "used", `String (engine used);
             "fallback", `Bool fallback ] in
  let one (name, { success; failure }) =
    `Assoc [ "engine", `String name; "last_success_at", nullable (fun at -> `Float at) success;
             "failure", nullable failure_json failure ] in
  let ordered = List.sort (fun (a, _) (b, _) -> String.compare a b) entries in
  `Assoc [ "elevenlabs_key", `String credential; "latest_render", nullable recording latest;
           "engines", `List (List.map one ordered) ]
