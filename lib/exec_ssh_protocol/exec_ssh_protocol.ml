(* Protocol codec for the Phase 1 SSH remote execution lane.
   See the .mli — it is the SSOT contract for the wire format. *)

(* Every wire major this build reads and writes, closed. v2 is v3 without
   [mode] and means [Effect], so a shim and a server one release apart keep
   talking: the newer side reads the other's probe and speaks the older
   version to it. Retiring v2 is deleting [V2] here; the compiler then
   points at every arm that spoke it. *)
type major =
  | V2
  | V3

type mode =
  | Effect
  | Observe
  | Guest_local
  | Terminal

type stdin = Framed of int64 | Interactive

type request =
  { v : major
  ; argv : string list
  ; env : (string * string) list
  ; cwd : string
  ; remote_root : string
  ; timeout_sec : float
  ; stdin : stdin
  ; mode : mode
  ; acceptance_frame : bool
  ; live_paths : bool
  }

type trailer =
  { v : major
  ; exit : int option
  ; signal : int option
  ; timed_out : bool
  ; shim_error : string option
  ; observed_syscalls : int list
  }

type execution_boundary =
  | Sandbox_applied
  | Setup_failed
  | Exec_failed
  | Child_ack_unavailable
  | Refused
  | Refused_socket
  | Refused_write

type execution_receipt = { mode : mode; boundary : execution_boundary }

type probe =
  { name : string
  ; version : string
  ; capabilities : string list
  ; release : string option
  ; source_identity : Source_identity.t option
  ; boot_id : string option
  }

let newest = V3
let majors = [ V2; V3 ]

let int_of_major = function
  | V2 -> 2
  | V3 -> 3

let major_of_int = function
  | 2 -> Some V2
  | 3 -> Some V3
  | _ -> None

let protocol_version = int_of_major newest

let majors_text () =
  String.concat ", " (List.map (fun m -> "v" ^ string_of_int (int_of_major m)) majors)

(* The numeric prefix of a dotted version: "3.0.0" -> 3. *)
let major_int_of_version s =
  let n = String.length s in
  let rec stop i =
    if i < n && s.[i] >= '0' && s.[i] <= '9' then stop (i + 1) else i
  in
  let e = stop 0 in
  if e = 0 then None else int_of_string_opt (String.sub s 0 e)

let major_of_probe (p : probe) : (major, string) result =
  match major_int_of_version p.version with
  | None -> Error (Printf.sprintf "the shim's version %S has no numeric major" p.version)
  | Some n ->
    (match major_of_int n with
     | Some major -> Ok major
     | None ->
       Error
         (Printf.sprintf "the shim speaks v%d and this build speaks %s" n (majors_text ())))

let observe_capability = "observe"
let effect_box_capability = "effect_box"
let user_notif_capability = "user_notif"
let request_acceptance_capability = "request_acceptance_frame"
let interactive_stdin_capability = "interactive_stdin"
let live_paths_env_name = "MASC_LIVE_PATHS"

let supports_interactive_stdin probe =
  match major_of_probe probe with
  | Ok V3 -> List.mem interactive_stdin_capability probe.capabilities
  | Ok V2 | Error _ -> false

let github_token_env_names =
  [ "GH_TOKEN"
  ; "GITHUB_TOKEN"
  ; "GH_ENTERPRISE_TOKEN"
  ; "GITHUB_ENTERPRISE_TOKEN"
  ]
;;

let keeper_git_author_env_names = [ "GIT_AUTHOR_NAME"; "GIT_COMMITTER_NAME" ]

let keeper_git_author_env ~keeper_name =
  List.map (fun name -> name, keeper_name) keeper_git_author_env_names
;;

let denylisted_env_name name =
  List.mem
    name
    [ "PATH"; "HOME"; "LD_PRELOAD"; "LD_LIBRARY_PATH"; "BASH_ENV"; "ENV" ]
  || String.starts_with ~prefix:"DYLD_" name
;;

let default_scratch_root = "/tmp"
let effect_shared_tmp = "/tmp"

let mode_to_string = function
  | Effect -> "effect"
  | Observe -> "observe"
  | Guest_local -> "guest_local"
  | Terminal -> "terminal"

let mode_of_string = function
  | "effect" -> Some Effect
  | "observe" -> Some Observe
  | "guest_local" -> Some Guest_local
  | "terminal" -> Some Terminal
  | _ -> None

let shim_config_env_var = "MASC_EXEC_SHIM_CONFIG"

let trailer_wrapper_key = "masc_exec_result"
let acceptance_wrapper_key = "masc_request_accepted"

let rs = '\x1e'

let transport_error fmt =
  Printf.ksprintf (fun m -> Error ("remote_ssh_transport_error: " ^ m)) fmt

let version_error fmt =
  Printf.ksprintf (fun m -> Error ("remote_ssh_version_error: " ^ m)) fmt

(* --- small result helpers --- *)

let ( >>= ) = Result.bind

open Result.Syntax

let b64_encode s = Base64.encode_string s

let b64_decode ~what s =
  match Base64.decode s with
  | Ok d -> Ok d
  | Error (`Msg m) -> transport_error "base64 decode of %s: %s" what m

(* --- request frame --- *)

(* The [mode] field is v3's addition; a v2 frame has no such field, and a
   v2 shim would refuse one it did not expect. Every other field is the
   same in both majors. *)
let json_of_request (r : request) : Yojson.Safe.t =
  `Assoc
    ([ "v", `Int (int_of_major r.v)
     ; "argv", `List (List.map (fun a -> `String (b64_encode a)) r.argv)
     ; ( "env"
       , `List
           (List.map
              (fun (k, v) -> `List [ `String (b64_encode k); `String (b64_encode v) ])
              r.env) )
     ; "cwd", `String (b64_encode r.cwd)
     ; "remote_root", `String (b64_encode r.remote_root)
     ; "timeout_sec", `Float r.timeout_sec
     ]
     @ (match r.stdin with
        | Framed length -> [ "stdin_len", `Intlit (Int64.to_string length) ]
        | Interactive -> [ "stdin_stream", `Bool true ])
     @ (match r.v with
        | V2 -> []
        | V3 -> [ "mode", `String (mode_to_string r.mode) ])
     @ (if r.acceptance_frame then [ "acceptance_frame", `Bool true ] else [])
     @ (if r.live_paths then [ "live_paths", `Bool true ] else []))

(* A v2 shim has no box to build, so a v2 frame has no box to ask for. *)
let asks_a_box_of_v2 (r : request) =
  match r.v, r.mode with
  | V2, (Observe | Guest_local | Terminal) -> true
  | V2, Effect | V3, (Effect | Observe | Guest_local | Terminal) -> false

(* Only a v3 shim advertises [request_acceptance_capability], so a v2 frame
   that asks for the frame asks a shim that cannot answer. *)
let asks_acceptance_of_v2 (r : request) =
  match r.v with
  | V2 -> r.acceptance_frame
  | V3 -> false

let encode_request (r : request) ~stdin : (string, string) result =
  let stdin_bytes = String.length stdin in
  let* () = match r.v, r.stdin with
    | V2, Interactive -> version_error "interactive stdin requires v3"
    | (V2 | V3), Framed length when length <> Int64.of_int stdin_bytes ->
      transport_error "request stdin_len (%Ld) does not match the stdin payload (%d bytes)"
        length stdin_bytes
    | V3, Interactive when stdin_bytes <> 0 ->
      transport_error "interactive stdin cannot carry an initial payload"
    | (V2 | V3), Framed _ | V3, Interactive -> Ok () in
  match classify_float r.timeout_sec with
  | FP_nan | FP_infinite ->
    transport_error "request timeout_sec is not finite (%F)" r.timeout_sec
  | FP_normal | FP_subnormal | FP_zero -> if asks_acceptance_of_v2 r then
      version_error
        "a v2 frame cannot ask for the acceptance frame: the endpoint's shim speaks v2"
    else if asks_a_box_of_v2 r then
      version_error
        "a v2 frame cannot ask for the %s box: the endpoint's shim speaks v2 and runs \
         every request unboxed"
        (mode_to_string r.mode)
    else begin
      let json = Yojson.Safe.to_string (json_of_request r) in
      let json_len = String.length json in
      let frame = Bytes.create (8 + json_len + stdin_bytes) in
      (* 8-byte big-endian length: json_len + stdin_len *)
      let rec put i v =
        if i >= 0 then begin
          Bytes.set frame i (Char.chr (Int64.to_int (Int64.logand v 0xffL)));
          put (i - 1) (Int64.shift_right_logical v 8)
        end
      in
      put 7 (Int64.of_int (json_len + stdin_bytes));
      Bytes.blit_string json 0 frame 8 json_len;
      Bytes.blit_string stdin 0 frame (8 + json_len) stdin_bytes;
      Ok (Bytes.unsafe_to_string frame)
    end

(* Byte index just past the end of the JSON value starting at [start],
   or [None] if the value is unterminated.  Tracks string state (with
   backslash escapes) and {}/[] nesting.  Exact for any frame this
   module emits: base64 payloads contain no quotes or backslashes, and
   the remaining fields are numbers.  Hand-rolled instead of a JSON
   streaming parser because the raw stdin bytes immediately follow the
   JSON and a parser with token lookahead could choke on them. *)
let json_value_end s ~start : int option =
  let n = String.length s in
  let rec scan i depth in_str =
    if i >= n then None
    else begin
      match s.[i], in_str with
      | '\\', true -> if i + 1 < n then scan (i + 2) depth true else None
      | '"', true -> scan (i + 1) depth false
      | _, true -> scan (i + 1) depth true
      | '"', false -> scan (i + 1) depth true
      | ('{' | '['), false -> scan (i + 1) (depth + 1) false
      | ('}' | ']'), false ->
        if depth = 1 then Some (i + 1) else scan (i + 1) (depth - 1) false
      | _, false -> scan (i + 1) depth false
    end
  in
  if start < n && (s.[start] = '{' || s.[start] = '[') then scan start 0 false
  else None

let parse_json ~what s : (Yojson.Safe.t, string) result =
  match Yojson.Safe.from_string s with
  | json -> Ok json
  | exception Yojson.Json_error m ->
    transport_error "invalid %s JSON: %s" what m

let member ~what name fields =
  match List.assoc_opt name fields with
  | Some v -> Ok v
  | None -> transport_error "%s JSON missing field %S" what name

let expect_assoc ~what : Yojson.Safe.t -> ((string * Yojson.Safe.t) list, string) result =
  function
  | `Assoc fields -> Ok fields
  | _ -> transport_error "%s JSON is not an object" what

let expect_int ~what name : Yojson.Safe.t -> (int, string) result = function
  | `Int i -> Ok i
  | _ -> transport_error "%s field %S is not an int" what name

let expect_int64 ~what name : Yojson.Safe.t -> (int64, string) result = function
  | `Int i -> Ok (Int64.of_int i)
  | `Intlit s ->
    (match Int64.of_string_opt s with
     | Some i -> Ok i
     | None -> transport_error "%s field %S is not an int64" what name)
  | _ -> transport_error "%s field %S is not an int64" what name

let expect_float ~what name : Yojson.Safe.t -> (float, string) result = function
  | `Float f -> Ok f
  | `Int i -> Ok (Float.of_int i)
  | _ -> transport_error "%s field %S is not a float" what name

let expect_string ~what name : Yojson.Safe.t -> (string, string) result = function
  | `String s -> Ok s
  | _ -> transport_error "%s field %S is not a string" what name

let expect_string_list ~what name : Yojson.Safe.t -> (string list, string) result =
  function
  | `List l ->
    let rec go acc = function
      | [] -> Ok (List.rev acc)
      | `String s :: tl -> go (s :: acc) tl
      | _ -> transport_error "%s field %S is not a string list" what name
    in
    go [] l
  | _ -> transport_error "%s field %S is not a string list" what name

let expect_b64_list ~what name json : (string list, string) result =
  let* l = expect_string_list ~what name json in
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | s :: tl ->
      (match b64_decode ~what:name s with
       | Ok d -> go (d :: acc) tl
       | Error _ as e -> e)
  in
  go [] l

let expect_int_list ~what name : Yojson.Safe.t -> (int list, string) result = function
  | `List l ->
    let rec go acc = function
      | [] -> Ok (List.rev acc)
      | `Int i :: tl -> go (i :: acc) tl
      | _ -> transport_error "%s field %S is not an int list" what name
    in
    go [] l
  | _ -> transport_error "%s field %S is not an int list" what name

let expect_opt_int ~what name : Yojson.Safe.t -> (int option, string) result = function
  | `Null -> Ok None
  | `Int i -> Ok (Some i)
  | _ -> transport_error "%s field %S is not an int or null" what name

let expect_opt_string ~what name : Yojson.Safe.t -> (string option, string) result =
  function
  | `Null -> Ok None
  | `String s -> Ok (Some s)
  | _ -> transport_error "%s field %S is not a string or null" what name

let expect_bool ~what name : Yojson.Safe.t -> (bool, string) result = function
  | `Bool b -> Ok b
  | _ -> transport_error "%s field %S is not a bool" what name

let check_version ~what v =
  match major_of_int v with
  | Some major -> Ok major
  | None -> version_error "%s carries v=%d, this build speaks %s" what v (majors_text ())

let request_of_json (json : Yojson.Safe.t) : (request, string) result =
  let what = "request" in
  let* fields = expect_assoc ~what json in
  let* v = member ~what "v" fields >>= expect_int ~what "v" >>= check_version ~what in
  let* argv = member ~what "argv" fields >>= expect_b64_list ~what "argv" in
  let* env_json = member ~what "env" fields in
  let* env =
    match env_json with
    | `List pairs ->
      let rec go acc = function
        | [] -> Ok (List.rev acc)
        | `List [ `String k; `String v ] :: tl ->
          (match b64_decode ~what:"env name" k, b64_decode ~what:"env value" v with
           | Ok k, Ok v -> go ((k, v) :: acc) tl
           | (Error _ as e), _ | _, (Error _ as e) -> e)
        | _ -> transport_error "request field %S is not a list of name/value pairs" "env"
      in
      go [] pairs
    | _ -> transport_error "request field %S is not a list" "env"
  in
  let* cwd_json = member ~what "cwd" fields >>= expect_string ~what "cwd" in
  let* cwd = b64_decode ~what:"cwd" cwd_json in
  let* remote_root_json =
    member ~what "remote_root" fields >>= expect_string ~what "remote_root"
  in
  let* remote_root = b64_decode ~what:"remote_root" remote_root_json in
  let* timeout_sec = member ~what "timeout_sec" fields >>= expect_float ~what "timeout_sec" in
  let* stdin =
    (* An old decoder requires stdin_len. Omitting it on an interactive
       request makes stale capability observations fail before child spawn. *)
    match List.filter (fun (name, _) -> name = "stdin_len" || name = "stdin_stream") fields with
    | ["stdin_len", value] ->
      let* length = expect_int64 ~what "stdin_len" value in
      if length < 0L then transport_error "request stdin_len is negative (%Ld)" length
      else Ok (Framed length)
    | ["stdin_stream", `Bool true] ->
      (match v with V3 -> Ok Interactive | V2 -> version_error "interactive stdin requires v3")
    | [] -> transport_error "request must declare stdin_len or stdin_stream"
    | [_] -> transport_error "request stdin_stream must be true"
    | _ :: _ :: _ -> transport_error "request input declaration is ambiguous or duplicated"
  in
  (* v2 has no [mode] and means [Effect]; a v2 frame that carries one is a
     frame from a build that does not know what v2 is, refused by name. v3
     requires it. *)
  let* mode =
    match v, List.assoc_opt "mode" fields with
    | V2, None -> Ok Effect
    | V2, Some _ ->
      version_error "request carries v=2 and a mode field; a v2 frame has no box to ask for"
    | V3, None -> transport_error "request field %S is missing" "mode"
    | V3, Some json ->
      let* mode_text = expect_string ~what "mode" json in
      (match mode_of_string mode_text with
       | Some mode -> Ok mode
       | None ->
         transport_error
           "request field %S is %S; this build speaks effect, observe, guest_local"
           "mode" mode_text)
  in
  (* Absent means no frame, which is every request an older host sends. *)
  let* acceptance_frame =
    match List.assoc_opt "acceptance_frame" fields with
    | None -> Ok false
    | Some json -> expect_bool ~what "acceptance_frame" json
  in
  let* live_paths =
    match List.assoc_opt "live_paths" fields with
    | None -> Ok false
    | Some json -> expect_bool ~what "live_paths" json
  in
  (match classify_float timeout_sec with
   | FP_nan | FP_infinite ->
     transport_error "request timeout_sec is not finite (%F)" timeout_sec
   | FP_normal | FP_subnormal | FP_zero ->
       Ok { v; argv; env; cwd; remote_root; timeout_sec; stdin; mode
          ; acceptance_frame; live_paths })

let decode_request (frame : string) : (request * string, string) result =
  let n = String.length frame in
  if n < 8 then
    transport_error "frame is %d bytes, shorter than the 8-byte length prefix" n
  else begin
    let declared = ref 0L in
    for i = 0 to 7 do
      declared :=
        Int64.logor (Int64.shift_left !declared 8) (Int64.of_int (Char.code frame.[i]))
    done;
    let payload = n - 8 in
    if Int64.compare !declared 0L < 0 || !declared <> Int64.of_int payload then
      transport_error
        "length prefix declares %Ld bytes but the frame carries %d payload bytes"
        !declared payload
    else begin
      match json_value_end frame ~start:8 with
      | None -> transport_error "unterminated request JSON"
      | Some jend ->
        let* json = parse_json ~what:"request" (String.sub frame 8 (jend - 8)) in
        let* r = request_of_json json in
        let stdin = String.sub frame jend (n - jend) in
        let actual = Int64.of_int (String.length stdin) in
        match r.stdin with
        | Framed length when length <> actual ->
          transport_error
            "stdin_len mismatch: JSON declares %Ld bytes but the frame carries %Ld (refusing a truncated read)"
            length actual
        | Interactive when actual <> 0L ->
          transport_error "interactive stdin cannot carry an initial payload"
        | Framed _ | Interactive -> Ok (r, stdin)
    end
  end

(* --- result trailer --- *)

(* [plan] names the box the mode asks for. For [Effect] it keeps its wire
   value "unrestricted" although the Effect box is a filesystem allowlist
   (RFC effect-mode-stays-inside-the-keeper-root): a shim is replaced on its
   endpoints before the server that reads its receipts, and a server that
   knows only this name refuses any other. Renaming it needs a request-side
   signal and belongs to a later protocol version. [boundary] says whether
   the box was applied. *)
let execution_receipt_to_yojson { mode; boundary } =
  let plan = match mode with
    | Effect -> "unrestricted"
    | Observe -> "filesystem_and_network_box"
    | Guest_local -> "network_box"
    | Terminal -> "terminal_box"
  in
  let boundary = match boundary with
    | Sandbox_applied -> "sandbox_applied"
    | Setup_failed -> "setup_failed"
    | Exec_failed -> "exec_failed"
    | Child_ack_unavailable -> "child_ack_unavailable"
    | Refused -> "refused"
    | Refused_socket -> "refused_socket"
    | Refused_write -> "refused_write"
  in
  `Assoc ["mode", `String (mode_to_string mode); "plan", `String plan;
          "boundary", `String boundary]

let execution_receipt_of_json json =
  let what = "execution receipt" in
  let* fields = expect_assoc ~what json in
  let* mode = member ~what "mode" fields >>= expect_string ~what "mode" in
  let* mode = match mode_of_string mode with
    | Some mode -> Ok mode
    | None -> transport_error "execution receipt has unknown mode"
  in
  let* plan = member ~what "plan" fields >>= expect_string ~what "plan" in
  let* () = match mode, plan with
    | Effect, "unrestricted"
    | Observe, "filesystem_and_network_box"
    | Guest_local, "network_box"
    | Terminal, "terminal_box" -> Ok ()
    | (Effect | Observe | Guest_local | Terminal), _ ->
      transport_error "execution receipt mode and plan disagree"
  in
  let* boundary = member ~what "boundary" fields >>= expect_string ~what "boundary" in
  let* boundary = match boundary with
    | "sandbox_applied" -> Ok Sandbox_applied
    | "setup_failed" -> Ok Setup_failed
    | "exec_failed" -> Ok Exec_failed
    | "child_ack_unavailable" -> Ok Child_ack_unavailable
    | "refused" -> Ok Refused
    | "refused_socket" -> Ok Refused_socket
    | "refused_write" -> Ok Refused_write
    | _ -> transport_error "execution receipt has unknown boundary"
  in
  Ok { mode; boundary }

let render_trailer ?execution_receipt (t : trailer) : string =
  let body =
    `Assoc
      ([ "v", `Int (int_of_major t.v)
      ; "exit", Json_encode.option (fun i -> `Int i) t.exit
      ; "signal", Json_encode.option (fun i -> `Int i) t.signal
      ; "timed_out", `Bool t.timed_out
      ; "shim_error", Json_encode.option (fun s -> `String s) t.shim_error
      ]
      @ (if t.observed_syscalls = [] then []
         else [ "observed_syscalls", `List (List.map (fun i -> `Int i) t.observed_syscalls) ])
      @ match execution_receipt with
      | None -> []
      | Some receipt -> ["execution_receipt", execution_receipt_to_yojson receipt])
  in
  Printf.sprintf "%c%s%c" rs
    (Yojson.Safe.to_string (`Assoc [ trailer_wrapper_key, body ]))
    rs

let trailer_of_json (json : Yojson.Safe.t) : (trailer, string) result =
  let what = "trailer" in
  let* fields = expect_assoc ~what json in
  let* wrapped = member ~what trailer_wrapper_key fields >>= expect_assoc ~what in
  let* v = member ~what "v" wrapped >>= expect_int ~what "v" >>= check_version ~what in
  let* exit = member ~what "exit" wrapped >>= expect_opt_int ~what "exit" in
  let* signal = member ~what "signal" wrapped >>= expect_opt_int ~what "signal" in
  let* timed_out = member ~what "timed_out" wrapped >>= expect_bool ~what "timed_out" in
  let* shim_error =
    member ~what "shim_error" wrapped >>= expect_opt_string ~what "shim_error"
  in
  let* observed_syscalls =
    match List.assoc_opt "observed_syscalls" wrapped with
    | None -> Ok []
    | Some json -> expect_int_list ~what "observed_syscalls" json
  in
  let set_count =
    (if exit = None then 0 else 1)
    + (if signal = None then 0 else 1)
    + (if shim_error = None then 0 else 1)
  in
  if set_count > 1 then
    transport_error
      "malformed trailer: exit/signal/shim_error are mutually exclusive"
  else if set_count = 0 && not timed_out then
    transport_error
      "malformed trailer: no exit, signal or shim_error and timed_out is false"
  else
    Ok { v; exit; signal; timed_out; shim_error; observed_syscalls }

let parse_trailer (tail : string) : (trailer, string) result =
  match String.rindex_opt tail rs with
  | None -> transport_error "no trailer delimiter in the stderr tail"
  | Some j ->
    if j = 0 then
      transport_error "lone trailer delimiter at byte 0, no opening delimiter"
    else begin
      match String.rindex_from_opt tail (j - 1) rs with
      | None -> transport_error "only one trailer delimiter in the stderr tail"
      | Some i ->
        let* json = parse_json ~what:"trailer" (String.sub tail (i + 1) (j - i - 1)) in
        trailer_of_json json
    end

let parse_execution_receipt tail =
  let* _trailer = parse_trailer tail in
  match String.rindex_opt tail rs with
  | None -> transport_error "no trailer delimiter"
  | Some closing ->
    (match String.rindex_from_opt tail (closing - 1) rs with
     | None -> transport_error "no opening trailer delimiter"
     | Some opening ->
       let what = "trailer" in
       let* json = parse_json ~what (String.sub tail (opening + 1) (closing - opening - 1)) in
       let* fields = expect_assoc ~what json in
       let* wrapped = member ~what trailer_wrapper_key fields >>= expect_assoc ~what in
       match List.assoc_opt "execution_receipt" wrapped with
       | None -> Ok None
       | Some json -> Result.map Option.some (execution_receipt_of_json json))

(* --- request acceptance frame --- *)

let render_acceptance_frame (v : major) : string =
  Printf.sprintf "%c%s%c" rs
    (Yojson.Safe.to_string
       (`Assoc [ acceptance_wrapper_key, `Assoc [ "v", `Int (int_of_major v) ] ]))
    rs

type acceptance_head =
  | Head_pending
  | Head_payload
  | Head_frame of { v : major; preamble : string; rest : string }

(* The transport (ssh, container exec) may print a line of its own before the
   shim runs, so the frame is the first record separator in the stream, not
   necessarily the first byte. The bound covers such a line plus the frame; a
   head that has not resolved within it is payload. *)
let acceptance_frame_max_bytes = 4096

(* Every frame this build can read starts this way, so a held tail that is
   not a prefix of one can never become a frame. *)
let is_acceptance_frame_prefix tail =
  List.exists
    (fun v -> String.starts_with ~prefix:tail (render_acceptance_frame v))
    majors

(* A frame is exactly the bytes [render_acceptance_frame] writes, so whether a
   head is one depends only on its first bytes from the opening separator: a
   reader that sees the stream in pieces and one that sees it whole cannot
   disagree. A JSON reader would accept a frame spaced differently once it
   closed, and refuse it earlier, at the first space. *)
let split_acceptance_head (head : string) : acceptance_head =
  let n = String.length head in
  match String.index_opt head rs with
  | None -> if n >= acceptance_frame_max_bytes then Head_payload else Head_pending
  (* The bound is on where the frame starts. With no separator by the bound,
     the first one is past it, so this and the next arm say the same thing. *)
  | Some opening when opening >= acceptance_frame_max_bytes -> Head_payload
  | Some opening ->
    let tail = String.sub head opening (n - opening) in
    let whole v = render_acceptance_frame v in
    (match List.find_opt (fun v -> String.starts_with ~prefix:(whole v) tail) majors with
     | Some v ->
       let length = String.length (whole v) in
       Head_frame
         { v
         ; preamble = String.sub head 0 opening
         ; rest = String.sub tail length (String.length tail - length)
         }
     | None ->
       if is_acceptance_frame_prefix tail then Head_pending else Head_payload)

(* The stream ended while [head] was still pending. A held tail that is a
   prefix of a frame starting within the acceptance bound is what the wire cut
   off, not payload. *)
let settle_acceptance_head (head : string) : string =
  match String.index_opt head rs with
  | Some opening
    when opening < acceptance_frame_max_bytes
      && is_acceptance_frame_prefix (String.sub head opening (String.length head - opening)) ->
    String.sub head 0 opening
  | Some _ | None -> head

(* --- shim probe --- *)

(* The key that carries a {!Source_identity} in the probe's answer and in the
   guest agent's hello. *)
let source_identity_field = "source_identity"

let source_identity_member = function
  | None -> []
  | Some identity -> [ source_identity_field, `String (Source_identity.to_string identity) ]

let render_probe (p : probe) : string =
  Yojson.Safe.to_string
    (`Assoc
      ([ "name", `String p.name
       ; "version", `String p.version
       ; "capabilities", `List (List.map (fun c -> `String c) p.capabilities)
       ]
       @ (match p.release with None -> [] | Some release -> [ "release", `String release ])
       @ source_identity_member p.source_identity
       @ (match p.boot_id with None -> [] | Some boot_id -> [ "boot_id", `String boot_id ])))

let parse_probe (s : string) : (probe, string) result =
  let what = "probe" in
  let* json = parse_json ~what s in
  let* fields = expect_assoc ~what json in
  let* name = member ~what "name" fields >>= expect_string ~what "name" in
  let* version = member ~what "version" fields >>= expect_string ~what "version" in
  let* capabilities =
    member ~what "capabilities" fields >>= expect_string_list ~what "capabilities"
  in
  let release =
    match List.assoc_opt "release" fields with
    | Some (`String release) when release <> "" -> Some release
    | Some _ | None -> None
  in
  let source_identity =
    match List.assoc_opt source_identity_field fields with
    | Some (`String identity) -> Source_identity.of_string identity
    | Some _ | None -> None
  in
  let boot_id =
    match List.assoc_opt "boot_id" fields with
    | Some (`String raw) ->
      (match Uuidm.of_string raw with
       | Some uuid when String.equal (String.lowercase_ascii raw) (Uuidm.to_string uuid) ->
         Some (Uuidm.to_string uuid)
       | Some _ | None -> None)
    | Some _ | None -> None
  in
  Ok { name; version; capabilities; release; source_identity; boot_id }

module Relay = struct
  let version = 2

  let serve_flag = "--serve"
  let serve_vsock_flag = "--serve-vsock"
  let vsock_port = 1023
  let policy_port = 1022
  let policy_socket_path = "/run/masc-egress.sock"

  type request_kind =
    | Run
    | Probe
    | Interactive_run
    | Vsock_interactive_run
    | Save

  let request_kind_byte = function
    | Run -> 'R'
    | Probe -> 'P'
    | Interactive_run -> 'I'
    | Vsock_interactive_run -> 'V'
    | Save -> 'S'

  let request_kind_of_byte = function
    | 'R' -> Some Run
    | 'P' -> Some Probe
    | 'I' -> Some Interactive_run
    | 'V' -> Some Vsock_interactive_run
    | 'S' -> Some Save
    | _ -> None

  let input_block_header_bytes = 2
  let input_block_max_bytes = 0xffff

  type exit_status =
    | Exited of int
    | Signaled of int

  type hello =
    { relay_version : int
    ; source_identity : Source_identity.t option
    ; root_read_only : bool
    ; uid : int
    ; gid : int
    ; no_new_privs : bool
    }

  type chunk =
    | Hello of hello
    | Stdout of string
    | Stderr of string
    | Exit of exit_status
    | Unsaved of string

  (* One read from a guest pipe is at most this much, so one read is one
     chunk. *)
  let max_payload_bytes = 65536
  let header_bytes = 5

  type kind =
    | Kind_hello
    | Kind_stdout
    | Kind_stderr
    | Kind_exit
    | Kind_unsaved

  let kind_byte = function
    | Kind_hello -> '\001'
    | Kind_stdout -> '\002'
    | Kind_stderr -> '\003'
    | Kind_exit -> '\004'
    | Kind_unsaved -> '\005'

  let kind_of_byte = function
    | '\001' -> Some Kind_hello
    | '\002' -> Some Kind_stdout
    | '\003' -> Some Kind_stderr
    | '\004' -> Some Kind_exit
    | '\005' -> Some Kind_unsaved
    | _ -> None

  let exit_tag_exited = '\000'
  let exit_tag_signaled = '\001'
  let exit_payload_bytes = 5

  let frame kind payload =
    let length = String.length payload in
    let bytes = Bytes.create (header_bytes + length) in
    Bytes.set bytes 0 (kind_byte kind);
    Bytes.set_int32_be bytes 1 (Int32.of_int length);
    Bytes.blit_string payload 0 bytes header_bytes length;
    Bytes.unsafe_to_string bytes

  let rec frames kind payload =
    let length = String.length payload in
    if length <= max_payload_bytes
    then [ frame kind payload ]
    else
      frame kind (String.sub payload 0 max_payload_bytes)
      :: frames kind (String.sub payload max_payload_bytes (length - max_payload_bytes))

  (* [source_identity] may be absent: an agent built before identities, or
     by a build that knew none, still says hello, and the host refuses it by
     name rather than as an unreadable hello. *)
  let hello_fields =
    [ "relay_version"; source_identity_field; "root_read_only"; "uid"; "gid"
    ; "no_new_privs" ]

  let hello_to_json (hello : hello) =
    `Assoc
      ([ "relay_version", `Int hello.relay_version ]
       @ source_identity_member hello.source_identity
       @ [ "root_read_only", `Bool hello.root_read_only
         ; "uid", `Int hello.uid
         ; "gid", `Int hello.gid
         ; "no_new_privs", `Bool hello.no_new_privs
         ])

  let exit_payload = function
    | Exited code -> exit_tag_exited, code
    | Signaled signal -> exit_tag_signaled, signal

  let encode = function
    | Hello hello ->
      frame Kind_hello (Yojson.Safe.to_string (hello_to_json hello))
    | Stdout bytes -> String.concat "" (frames Kind_stdout bytes)
    | Stderr bytes -> String.concat "" (frames Kind_stderr bytes)
    | Exit status ->
      let tag, value = exit_payload status in
      let payload = Bytes.create exit_payload_bytes in
      Bytes.set payload 0 tag;
      Bytes.set_int32_be payload 1 (Int32.of_int value);
      frame Kind_exit (Bytes.unsafe_to_string payload)
    | Unsaved reason -> frame Kind_unsaved reason

  type decode_error =
    | Unknown_kind of int
    | Oversized of { length : int }
    | Malformed_hello of string
    | Malformed_exit of string

  type decoded =
    | Need_more
    | Chunk of { chunk : chunk; consumed : int }

  let decode_hello payload =
    let field fields name =
      match List.filter (fun (key, _) -> String.equal key name) fields with
      | [ (_, value) ] -> Ok value
      | [] -> Error (Malformed_hello (Printf.sprintf "field %S is missing" name))
      | _ :: _ :: _ -> Error (Malformed_hello (Printf.sprintf "field %S is repeated" name))
    in
    let int_field fields name =
      match field fields name with
      | Ok (`Int value) -> Ok value
      | Ok _ -> Error (Malformed_hello (Printf.sprintf "field %S is not an integer" name))
      | Error error -> Error error
    in
    let bool_field fields name =
      match field fields name with
      | Ok (`Bool value) -> Ok value
      | Ok _ -> Error (Malformed_hello (Printf.sprintf "field %S is not a boolean" name))
      | Error error -> Error error
    in
    let identity_field fields =
      match List.filter (fun (key, _) -> String.equal key source_identity_field) fields with
      | [] -> Ok None
      | [ (_, `String value) ] ->
        (match Source_identity.of_string value with
         | Some identity -> Ok (Some identity)
         | None ->
           Error
             (Malformed_hello
                (Printf.sprintf "field %S is not a source identity" source_identity_field)))
      | [ (_, _) ] ->
        Error
          (Malformed_hello (Printf.sprintf "field %S is not a string" source_identity_field))
      | _ :: _ :: _ ->
        Error
          (Malformed_hello (Printf.sprintf "field %S is repeated" source_identity_field))
    in
    match Yojson.Safe.from_string payload with
    | exception Yojson.Json_error detail -> Error (Malformed_hello detail)
    | `Assoc fields ->
      (match
         List.find_opt (fun (key, _) -> not (List.mem key hello_fields)) fields
       with
       | Some (key, _) ->
         Error (Malformed_hello (Printf.sprintf "field %S is not a hello field" key))
       | None ->
         Result.bind (int_field fields "relay_version") (fun relay_version ->
           Result.bind (identity_field fields) (fun source_identity ->
             Result.bind (bool_field fields "root_read_only") (fun root_read_only ->
               Result.bind (int_field fields "uid") (fun uid ->
                 Result.bind (int_field fields "gid") (fun gid ->
                   Result.map
                     (fun no_new_privs ->
                        Hello
                          { relay_version
                          ; source_identity
                          ; root_read_only
                          ; uid
                          ; gid
                          ; no_new_privs
                          })
                     (bool_field fields "no_new_privs")))))))
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (Malformed_hello "the hello is not a JSON object")

  let decode_exit payload =
    if String.length payload <> exit_payload_bytes
    then
      Error
        (Malformed_exit
           (Printf.sprintf "payload is %d bytes, not %d" (String.length payload)
              exit_payload_bytes))
    else
      let value = Int32.to_int (String.get_int32_be payload 1) in
      if Char.equal payload.[0] exit_tag_exited
      then Ok (Exit (Exited value))
      else if Char.equal payload.[0] exit_tag_signaled
      then Ok (Exit (Signaled value))
      else
        Error (Malformed_exit (Printf.sprintf "unknown exit tag %d" (Char.code payload.[0])))

  let decode buffer ~pos =
    let available = String.length buffer - pos in
    if available < header_bytes
    then Ok Need_more
    else
      match kind_of_byte buffer.[pos] with
      | None -> Error (Unknown_kind (Char.code buffer.[pos]))
      | Some kind ->
        let length = Int32.to_int (String.get_int32_be buffer (pos + 1)) in
        if length < 0 || length > max_payload_bytes
        then Error (Oversized { length })
        else if available < header_bytes + length
        then Ok Need_more
        else
          let payload = String.sub buffer (pos + header_bytes) length in
          let consumed = header_bytes + length in
          let chunk =
            match kind with
            | Kind_hello -> decode_hello payload
            | Kind_stdout -> Ok (Stdout payload)
            | Kind_stderr -> Ok (Stderr payload)
            | Kind_exit -> decode_exit payload
            | Kind_unsaved -> Ok (Unsaved payload)
          in
          Result.map (fun chunk -> Chunk { chunk; consumed }) chunk
end
