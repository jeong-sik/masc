module Wire = Graphql_hive_schema_publish

type 'stamp token =
  | Token of
      { value : string
      ; stamp : 'stamp
      }
  | No_token of string

type pair =
  { target : string
  ; sdl_sha256 : string
  }

type status =
  | Waiting_for_token of
      { at : float
      ; reason : string
      }
  | Skipped of pair
  | Published of
      { at : float
      ; initial : bool
      ; valid : bool
      ; link : string option
      ; pair_write_error : string option
      }
  | Retrying of
      { at : float
      ; reason : Wire.retry_reason
      ; next_in_seconds : float
      }
  | Stopped of
      { at : float
      ; reason : Wire.stop_reason
      }

let status_to_string = function
  | Waiting_for_token { reason; _ } -> "waiting for the registry token: " ^ reason
  | Skipped { target; sdl_sha256 } ->
    Printf.sprintf "already published to %s (sdl sha256 %s)" target sdl_sha256
  | Published { initial; valid; pair_write_error; _ } ->
    Printf.sprintf
      "published%s%s%s"
      (if initial then " (the target's first schema)" else "")
      (if valid then "" else "; Hive judged the schema invalid")
      (match pair_write_error with
       | None -> ""
       | Some error -> "; pair not saved: " ^ error)
  | Retrying { reason; next_in_seconds; _ } ->
    Printf.sprintf
      "retrying in %.0fs after %s"
      next_in_seconds
      (Wire.retry_reason_to_string reason)
  | Stopped { reason; _ } ->
    "stopped until the hive_registry record changes or the server restarts: "
    ^ Wire.stop_reason_to_string reason
;;

(* Where the next tick stands. [Stopped_on stamp]: the stopped attempt used
   the record [stamp]; only another record publishes again. *)
type 'stamp phase =
  | Pending
  | Stopped_on of 'stamp
  | Done

type 'stamp t =
  { pair_path : string
  ; pair : pair
  ; retry_seconds : float
  ; body : string
  ; read_token : unit -> 'stamp token
  ; same_stamp : 'stamp -> 'stamp -> bool
  ; post :
      headers:(string * string) list ->
      body:string ->
      (Masc_http_client.response, Masc_http_client.failure) result
  ; now : unit -> float
  ; mutable phase : 'stamp phase
  ; mutable status : status option
  }

type tick =
  | Wait of float
  | Finished

let pair_file_name = "schema-publish.json"

type running =
  | Not_started
  | No_stamped_commit
  | Started of (unit -> status option)
  | Ended of Graphql_hive_fiber.ended

let current_running : running Atomic.t = Atomic.make Not_started
let install_running running = Atomic.set current_running running
let running () = Atomic.get current_running
let dirname = "graphql-hive"
let sdl_sha256 sdl = Digestif.SHA256.(to_hex (digest_string sdl))

let pair_to_json { target; sdl_sha256 } =
  Yojson.Safe.to_string
    (`Assoc [ "target", `String target; "sdl_sha256", `String sdl_sha256 ])
;;

let pair_of_json = function
  | `Assoc fields ->
    (match List.assoc_opt "target" fields, List.assoc_opt "sdl_sha256" fields with
     | Some (`String target), Some (`String sdl_sha256) -> Some { target; sdl_sha256 }
     | _, _ -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

(* A pair file that is missing, unreadable or of another shape names no
   publish. The cost is one more publish of a schema Hive may already have,
   which Hive answers with success; the pair is then written again. *)
let load_pair path =
  if not (Sys.file_exists path)
  then None
  else (
    match Yojson.Safe.from_string (Fs_compat.load_file path) with
    | json -> pair_of_json json
    | exception (Sys_error _ | Yojson.Json_error _) -> None)
;;

let save_pair path pair =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | () -> Fs_compat.save_file_atomic path (pair_to_json pair)
  | exception Sys_error reason -> Error reason
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;

let equal_pair a b =
  String.equal a.target b.target && String.equal a.sdl_sha256 b.sdl_sha256
;;

let create
      ~pair_path
      ~target
      ~retry_seconds
      ~sdl
      ~commit
      ~author
      ~read_token
      ~same_stamp
      ~post
      ~now
  =
  let pair =
    { target = Graphql_hive_settings.Target.to_string target; sdl_sha256 = sdl_sha256 sdl }
  in
  let skipped =
    match load_pair pair_path with
    | Some saved -> equal_pair saved pair
    | None -> false
  in
  { pair_path
  ; pair
  ; retry_seconds = float_of_int retry_seconds
  ; body = Wire.request_body { Wire.target; sdl; commit; author }
  ; read_token
  ; same_stamp
  ; post
  ; now
  ; phase = (if skipped then Done else Pending)
  ; status = (if skipped then Some (Skipped pair) else None)
  }
;;

let attempt t ~token ~stamp =
  let answer = t.post ~headers:(Wire.request_headers ~token) ~body:t.body in
  let at = t.now () in
  match Wire.step ~retry_seconds:t.retry_seconds answer with
  | Wire.Published { initial; valid; link } ->
    let pair_write_error =
      match save_pair t.pair_path t.pair with
      | Ok () -> None
      | Error reason -> Some reason
    in
    t.phase <- Done;
    t.status <- Some (Published { at; initial; valid; link; pair_write_error });
    Finished
  | Wire.Retry_after { seconds; reason } ->
    t.phase <- Pending;
    t.status <- Some (Retrying { at; reason; next_in_seconds = seconds });
    Wait seconds
  | Wire.Stop reason ->
    t.phase <- Stopped_on stamp;
    t.status <- Some (Stopped { at; reason });
    Wait t.retry_seconds
;;

let tick t =
  match t.phase with
  | Done -> Finished
  | Pending ->
    (match t.read_token () with
     | Token { value; stamp } -> attempt t ~token:value ~stamp
     | No_token reason ->
       (* [at] is when the wait began; the same reason keeps it. *)
       (match t.status with
        | Some (Waiting_for_token { reason = held; _ }) when String.equal held reason -> ()
        | Some (Waiting_for_token _ | Skipped _ | Published _ | Retrying _ | Stopped _) | None ->
          t.status <- Some (Waiting_for_token { at = t.now (); reason }));
       Wait t.retry_seconds)
  | Stopped_on held ->
    (match t.read_token () with
     | Token { value; stamp } when not (t.same_stamp held stamp) ->
       attempt t ~token:value ~stamp
     | Token _ -> Wait t.retry_seconds
     | No_token reason ->
       (* The operator changed the record and it does not read now: that
          is the news, not the old stop. The next readable record
          publishes. *)
       t.phase <- Pending;
       t.status <- Some (Waiting_for_token { at = t.now (); reason });
       Wait t.retry_seconds)
;;

let status t = t.status

(* [seen] is the status [on_status] saw last, compared by identity: a tick
   that keeps the status keeps the same value. It starts at [None], so a
   skip found by {!create} is reported too. *)
let run ~sleep ~on_status t =
  let rec go seen =
    let next = tick t in
    let seen =
      match t.status with
      | Some status when not (Option.equal ( == ) seen (Some status)) ->
        on_status status;
        Some status
      | Some _ | None -> seen
    in
    match next with
    | Finished -> ()
    | Wait seconds ->
      sleep seconds;
      go seen
  in
  go None
;;
