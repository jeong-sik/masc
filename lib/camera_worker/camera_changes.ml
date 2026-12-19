let ( let* ) = Result.bind

type port = { key : string; masc_port : int; installation : string; binding : string }

let max_key_bytes = 4096
let max_answer_bytes = 2049
let send_seconds = 5.
let first_retry = 1.
let last_retry = 30.

let matches allowed name =
  String.length name > 0 && String.for_all allowed name

let installation_char = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true | _ -> false
let binding_char c = installation_char c || c = '.'

let port ~key ~masc_port =
  let binding_dir = Filename.dirname key in
  let installation_dir = Filename.dirname binding_dir in
  let installation = Filename.basename installation_dir in
  let binding = Filename.basename binding_dir in
  if Filename.is_relative key || masc_port < 1 || masc_port > 65535 then
    Error "Specify an absolute webhook key and the local MASC port"
  (* The installation also names a Patchbay module. Only the binding permits a dot. *)
  else if not (matches installation_char installation) || binding = "." || binding = ".."
          || not (matches binding_char binding) || Filename.basename key <> "signing"
          || Filename.basename (Filename.dirname installation_dir) <> "lane-webhooks" then
    Error "Use the selected installation's own lane-webhooks key"
  else Ok { key; masc_port; installation; binding }

let private_directory path =
  match Unix.lstat path with
  | stat when stat.st_kind = S_DIR && stat.st_uid = Unix.geteuid () && stat.st_perm land 0o022 = 0 -> Ok ()
  | _ | exception Unix.Unix_error _ -> Error "Use private webhook directories"

let private_file (stat : Unix.stats) =
  stat.st_kind = S_REG && stat.st_nlink = 1 && stat.st_uid = Unix.geteuid ()
  && stat.st_perm land 0o077 = 0 && stat.st_size >= 1 && stat.st_size <= max_key_bytes

let read_key t =
  let binding_dir = Filename.dirname t.key in
  let installation_dir = Filename.dirname binding_dir in
  let* () = match Unix.lstat (Filename.dirname installation_dir) with
    | stat when stat.st_kind = S_DIR -> Ok ()
    | _ | exception Unix.Unix_error _ -> Error "Use private webhook directories" in
  let* () = private_directory installation_dir in
  let* () = private_directory binding_dir in
  let refused = Error "Use a private signing file" in
  match Unix.lstat t.key with
  | exception Unix.Unix_error _ -> refused
  | before when not (private_file before) -> refused
  | before ->
    (match Unix.openfile t.key [ O_RDONLY; O_NONBLOCK; O_CLOEXEC ] 0 with
     | exception Unix.Unix_error _ -> refused
     | fd ->
       let close () = try Unix.close fd with Unix.Unix_error _ -> () in
       Fun.protect ~finally:close (fun () ->
         match Unix.fstat fd with
         | exception Unix.Unix_error _ -> refused
         | opened when opened.st_dev <> before.st_dev || opened.st_ino <> before.st_ino
                       || not (private_file opened) ->
           Error "The key changed during the read"
         | opened ->
           let buffer = Bytes.create (max_key_bytes + 1) in
           let rec fill at =
             match Unix.read fd buffer at (Bytes.length buffer - at) with
             | 0 -> at
             | count -> fill (at + count) in
           match fill 0 with
           | exception Unix.Unix_error _ -> refused
           | count when count = opened.st_size -> Ok (Bytes.sub_string buffer 0 count)
           | _ -> Error "The key changed during the read"))

type delivery = { path : string; body : string; signature : string; event_id : string }

let delivery t ~key (snapshot : Camera_preview.snapshot) =
  let* delivery_id =
    Addon_worker.stable_id [ "camera"; snapshot.epoch; string_of_int snapshot.revision ] in
  let* named = Addon_worker.stable_id [ "lane-webhook-named-v1"; t.installation; t.binding; delivery_id ] in
  let body = Yojson.Safe.to_string (`Assoc [
    "delivery_id", `String delivery_id;
    "payload", `Assoc [ "state", `String (Camera_preview.state_name snapshot.state);
                        "revision", `Int snapshot.revision ] ]) in
  Ok { path = Printf.sprintf "/api/v1/lane-webhooks/%s/%s" t.installation t.binding; body;
       signature = "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body));
       event_id = "webhook:" ^ named }

let acknowledged delivery ~status answer =
  status = 202
  && (match Yojson.Safe.from_string answer with
      | `Assoc fields ->
        (match List.assoc_opt "state" fields, List.assoc_opt "event_id" fields with
         | Some (`String ("retained" | "already_retained")), Some (`String event_id) ->
           String.equal event_id delivery.event_id
         | _, _ -> false)
      | _ -> false
      | exception Yojson.Json_error _ -> false)

let send ~clock ~net t snapshot =
  let* key = read_key t in
  let* delivery = delivery t ~key snapshot in
  let uri = Uri.make ~scheme:"http" ~host:"127.0.0.1" ~port:t.masc_port ~path:delivery.path () in
  let headers = Http.Header.of_list [ "Content-Type", "application/json";
                                      "X-MASC-Signature", delivery.signature ] in
  match
    Eio.Time.with_timeout_exn clock send_seconds (fun () ->
      Eio.Switch.run (fun sw ->
        let client = Cohttp_eio.Client.make ~https:None net in
        match Cohttp_eio.Client.call_result client ~sw ~headers
                ~body:(Cohttp_eio.Body.of_string delivery.body) `POST uri with
        | Error (Cohttp_eio.Client.Connection_closed | Invalid_response _) -> false
        | Ok (response, body) ->
          let answer = Eio.Buf_read.(take_all (of_flow ~max_size:max_answer_bytes body)) in
          acknowledged delivery ~status:(Http.Status.to_int (Http.Response.status response)) answer))
  with
  | acknowledged -> Ok acknowledged
  | exception (Eio.Time.Timeout | Eio.Io _ | Unix.Unix_error _ | End_of_file | Failure _
               | Eio.Buf_read.Buffer_limit_exceeded) ->
    Ok false

(* Keep the latest state. A delayed receipt must not delay the local stop
   button, so a send never holds the preview. *)
type signal = { changed : Eio.Condition.t; mutable dirty : bool }

let signal () = { changed = Eio.Condition.create (); dirty = false }
let notify signal = signal.dirty <- true; Eio.Condition.broadcast signal.changed

(* Whether the state changed since the last call; it forgets the change. *)
let take signal = let was = signal.dirty in signal.dirty <- false; was

(* One domain runs the preview and the sender, so no change falls between
   [take] and the await. *)
let wait ~clock signal limit =
  if not (take signal) then
    match limit with
    | None -> Eio.Condition.await_no_mutex signal.changed
    | Some seconds ->
      ignore (Eio.Time.with_timeout clock seconds (fun () ->
        Eio.Condition.await_no_mutex signal.changed; Ok ()))

let publish ~clock ~net t preview signal =
  let rec loop ~delivered ~delay =
    let snapshot = Camera_preview.snapshot preview in
    ignore (take signal : bool);
    let due = Camera_preview.remaining preview in
    if snapshot.revision <> delivered then
      match send ~clock ~net t snapshot with
      | Ok true -> loop ~delivered:snapshot.revision ~delay:first_retry
      | Ok false | Error _ ->
        let limit = match due with Some due -> Float.min delay due | None -> delay in
        wait ~clock signal (Some limit);
        loop ~delivered ~delay:(Float.min last_retry (delay *. 2.))
    else begin
      wait ~clock signal due;
      loop ~delivered ~delay
    end in
  loop ~delivered:(-1) ~delay:first_retry
