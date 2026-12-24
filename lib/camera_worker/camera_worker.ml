let ( let* ) = Result.bind

module Preview = Camera_preview
module Controls = Camera_controls
module Changes = Camera_changes

let default_port = 19473

let text = `Assoc [ "type", `String "string"; "minLength", `Int 1 ]

(* A person fills the action in a form the host draws from this schema: its
   titles and descriptions are the words of that form. *)
let asked title = `Assoc [ "type", `String "string"; "minLength", `Int 1; "title", `String title ]

let closed ?(words = []) properties =
  `Assoc (List.map (fun (key, value) -> key, `String value) words
          @ [ "type", `String "object"; "additionalProperties", `Bool false;
              "properties", `Assoc properties;
              "required", `List (List.map (fun (key, _) -> `String key) properties) ])

let operation =
  let choice value title =
    `Assoc [ "type", `String "string"; "const", `String value; "title", `String title ] in
  `Assoc [ "type", `String "string"; "title", `String "할 일";
           "oneOf", `List [ choice "request_preview" "미리보기 요청"; choice "disconnect" "연결 끊기" ] ]

let reference = closed [ "kind", text; "id", text; "revision_digest", text ]

(* A result row sends the revision it showed; a Patchbay cable sends the
   host's six-field action. *)
let row_action =
  closed ~words:[ "title", "이 기기에서 제어";
                  "description", "미리보기를 요청하거나 연결을 끊습니다. 영상 표시는 이 기기의 허용이 필요합니다." ]
    [ "action_id", operation;
      "revision", `Assoc [ "type", `String "integer"; "minimum", `Int 0; "title", `String "현재 변경 순서";
                           "description", `String "최근 상태에 표시된 변경 순서를 입력하세요." ] ]

let cable_words = [ "subject_key", "대상 키"; "source_event_id", "원본 이벤트 ID"; "patch_id", "패치 ID"; "cable_id", "연결 ID" ]
let cable_keys = List.map fst cable_words

let cable_action =
  closed ~words:[ "title", "연결 이벤트로 제어";
                  "description", "Patchbay에서 전달받은 이벤트를 직접 지정하는 고급 작업입니다." ]
    ([ "action_id", operation;
       "refs", `Assoc [ "type", `String "array"; "title", `String "참조 목록"; "items", reference ] ]
     @ List.map (fun (key, title) -> key, asked title) cable_words)

let action_schema = `Assoc [ "type", `String "object"; "oneOf", `List [ row_action; cable_action ] ]

let sorted_keys fields = List.sort String.compare (List.map fst fields)
let nonempty_string = function `String value -> value <> "" | _ -> false

let request_of = function
  | Some (`String "request_preview") -> Ok Camera_preview.Request_preview
  | Some (`String "disconnect") -> Ok Camera_preview.Disconnect
  | Some _ | None -> Error "unknown action"

let parse_action fields =
  let* request = request_of (List.assoc_opt "action_id" fields) in
  if sorted_keys fields = [ "action_id"; "revision" ] then
    match List.assoc_opt "revision" fields with
    | Some (`Int revision) when revision >= 0 -> Ok (request, Some revision)
    | Some _ | None -> Error "invalid revision"
  else if sorted_keys fields = List.sort String.compare ("action_id" :: "refs" :: cable_keys) then
    let reference_ok = function
      | `Assoc entry ->
        sorted_keys entry = [ "id"; "kind"; "revision_digest" ]
        && List.for_all (fun (_, value) -> nonempty_string value) entry
      | _ -> false in
    match List.assoc_opt "refs" fields with
    | Some (`List references)
      when List.for_all reference_ok references
        && List.for_all (fun key -> Option.fold ~none:false ~some:nonempty_string (List.assoc_opt key fields)) cable_keys ->
      Ok (request, None)
    | Some _ | None -> Error "invalid cable action"
  else Error "unexpected fields"

let server preview =
  let pinned = ref None in
  let same (context : Addon_worker.context) =
    match !pinned with
    | None -> true
    | Some (fixed : Addon_worker.context) ->
      String.equal fixed.instance_id context.instance_id && String.equal fixed.incarnation context.incarnation in
  let output transfer result =
    Ok { Addon_worker.transfer; result; rows = Camera_preview.rows preview; coverage = [] } in
  let observe context ~binding sources =
    if not (same context) then Error "wrong worker incarnation"
    else
      match binding, sources with
      | [ "sources", `List [] ], [] ->
        pinned := Some context;
        Ok (`Assoc [ "rows", `List (Camera_preview.rows preview); "coverage", `List [] ])
      | _, _ -> Error "camera has no sources" in
  let act context ~request_id:_ action =
    if not (same context) then Error "wrong worker incarnation"
    else
      match parse_action action with
      | Error _ ->
        output Lane_action_wire.Not_attempted (Error (`Assoc [ "reason", `String "invalid_request" ]))
      | Ok (request, revision) ->
        pinned := Some context;
        (* The transfer and the result both come from [taken], so a receipt
           never confirms a request from a stale row. *)
        let left = Camera_preview.taken (Camera_preview.ask preview request ~revision) in
        output
          (if Option.is_some left then Lane_action_wire.Completed else Lane_action_wire.Not_attempted)
          (Option.map (fun state -> `Assoc [ "state", `String (Camera_preview.state_name state) ]) left
           |> Option.to_result ~none:(`Assoc [ "reason", `String "stale_row" ])) in
  Addon_worker.acting_server ~name:"masc-camera" ~version:"0.2.0"
    ~description:"Read local camera connection status only." observe
    { tool = "request_preview"; description = "Ask the local operator to preview or disconnect.";
      input_schema = action_schema; act }

type options = { port : int; changes : Camera_changes.port option }

let usage =
  "usage: masc-addon-worker camera [--port N] [--masc-port N --webhook-key PATH]"

let options_of_args args =
  let port_number name value =
    match int_of_string_opt value with
    | Some port when port >= 0 && port <= 65535 -> Ok port
    | Some _ | None -> Error (name ^ " needs a port number\n" ^ usage) in
  let rec read ~port ~masc_port ~key = function
    | [] -> Ok (port, masc_port, key)
    | "--port" :: value :: rest ->
      let* port = port_number "--port" value in
      read ~port ~masc_port ~key rest
    | "--masc-port" :: value :: rest ->
      let* masc_port = port_number "--masc-port" value in
      read ~port ~masc_port:(Some masc_port) ~key rest
    | "--webhook-key" :: value :: rest -> read ~port ~masc_port ~key:(Some value) rest
    | _ :: _ -> Error usage in
  let* port, masc_port, key = read ~port:default_port ~masc_port:None ~key:None args in
  match masc_port, key with
  | None, None -> Ok { port; changes = None }
  | Some masc_port, Some key ->
    let* changes = Camera_changes.port ~key ~masc_port in
    Ok { port; changes = Some changes }
  | Some _, None | None, Some _ -> Error "--webhook-key and --masc-port must be passed together"

(* Random bytes for the epoch and the page's lease, in lowercase hex. *)
let token bytes =
  let raw = In_channel.with_open_bin "/dev/urandom" (fun channel -> really_input_string channel bytes) in
  String.concat "" (List.init bytes (fun index -> Printf.sprintf "%02x" (Char.code raw.[index])))

let run options (env : Eio_unix.Stdenv.base) =
  Eio.Switch.run (fun sw ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    let mono = Eio.Stdenv.mono_clock env in
    let socket =
      Eio.Net.listen net ~sw ~backlog:16 ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, options.port)) in
    let port = match Eio.Net.listening_addr socket with
      | `Tcp (_, port) -> port
      | `Unix _ -> options.port in
    let signal = Camera_changes.signal () in
    let preview =
      Camera_preview.create ~port
        ~monotonic_ms:(fun () -> Int64.to_int (Int64.div (Mtime.to_uint64_ns (Eio.Time.Mono.now mono)) 1_000_000L))
        ~wall:(fun () -> Eio.Time.now clock) ~token ~on_change:(fun () -> Camera_changes.notify signal) in
    let publish () =
      match options.changes with
      | None -> Eio.Fiber.await_cancel ()
      | Some target -> Camera_changes.publish ~clock ~net target preview signal in
    (* The page and the sender stop when the host closes stdio. *)
    Eio.Fiber.first
      (fun () -> Addon_worker.run (server preview) ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
      (fun () -> Eio.Fiber.both (fun () -> Camera_controls.serve preview ~port socket) publish))
