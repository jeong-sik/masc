type response =
  { status : int
  ; body : string
  ; rate_limit_remaining : int option
  ; rate_limit_reset : float option
  ; retry_after_s : int option
  }

let curl_meta_marker = "\n--MASC-GITHUB-META--\n"

(* [%header{...}] needs curl 7.84. An older curl prints the variable back
   unexpanded, which fails the number parse below and reads as "GitHub sent
   no such header" rather than as a wrong reset time. *)
let curl_write_out =
  curl_meta_marker
  ^ "%{http_code}\n%header{x-ratelimit-remaining}\n%header{x-ratelimit-reset}\n%header{retry-after}"

let curl_timeout_sec = 20

let response_of_curl_output output =
  match String_util.rfind_substring output curl_meta_marker with
  | None -> Error "curl output carried no status trailer"
  | Some idx ->
    let body = String.sub output 0 idx in
    let meta_start = idx + String.length curl_meta_marker in
    let meta = String.sub output meta_start (String.length output - meta_start) in
    (match String.split_on_char '\n' meta with
     | status_raw :: remaining_raw :: reset_raw :: retry_after_raw :: _ ->
       (match int_of_string_opt (String.trim status_raw) with
        | None | Some 0 -> Error "curl reported no HTTP status"
        | Some status ->
          Ok
            { status
            ; body
            ; rate_limit_remaining = int_of_string_opt (String.trim remaining_raw)
            ; rate_limit_reset = Option.map Float.of_int (int_of_string_opt (String.trim reset_raw))
            ; retry_after_s =
                (* GitHub sends delay-seconds; an HTTP-date or a negative
                   number is not a wait this reader can use, so it reads as
                   no header. *)
                (match int_of_string_opt (String.trim retry_after_raw) with
                 | Some seconds when seconds >= 0 -> Some seconds
                 | Some _ | None -> None)
            })
     | _ -> Error "curl status trailer is incomplete")

let rate_limited response =
  match response.status with
  | 429 -> true
  | 403 -> response.rate_limit_remaining = Some 0 || Option.is_some response.retry_after_s
  | _ -> false

(* The only two ways to talk to the API. Credentials go over stdin to
   curl and never appear in argv. Anonymous reads never receive a token. *)
type request = Authenticated of string * string list | Public of int

let run request ~url =
  let timeout, runner_timeout, stdin_content, options = match request with
    | Authenticated (token, options) ->
        curl_timeout_sec, curl_timeout_sec + 5, "Authorization: bearer " ^ token ^ "\n", options
    | Public seconds ->
        seconds, seconds, "Accept: application/vnd.github+json\nUser-Agent: MASC\n",
        ["-g"; "--http1.1"; "--proto"; "=https"; "--max-filesize";
         Int.to_string Tool_local_runtime_http.default_json_max_response_bytes] in
  let argv =
    ["curl"; "-q"; "-sS"; "--max-time"; Int.to_string timeout; "-H"; "@-"]
    @ options @ ["-w"; curl_write_out; "--"; url] in
  let status, stdout, stderr =
    Fd_accountant.observe ~kind:Sandbox_exec (fun () ->
      Process_eio.run_argv_with_stdin_and_status_split
        ~timeout_sec:(Float.of_int runner_timeout) ~stdin_content argv) in
  match status with
  | Unix.WEXITED 0 -> response_of_curl_output stdout
  | Unix.WEXITED code ->
      Error (Printf.sprintf "curl exit code %d: %s" code (String.trim stderr))
  | Unix.WSIGNALED signal -> Error (Printf.sprintf "curl killed by signal %d" signal)
  | Unix.WSTOPPED signal -> Error (Printf.sprintf "curl stopped by signal %d" signal)

let post ~url ~token ~body =
  run (Authenticated (token,
    ["-H"; "Content-Type: application/json"; "-H"; "Accept: application/json";
     "--data-binary"; Yojson.Safe.to_string body])) ~url

let get ~url ~token =
  run (Authenticated (token, ["-H"; "Accept: application/vnd.github+json"])) ~url

type public_read = Response of response | Unavailable | Rate_limited
type public_get = unit -> url:string -> public_read

(* Reset is for an exhausted primary quota only. GitHub can also ask for
   a secondary wait while that quota is still positive. For a 429 with
   neither delay, GitHub specifies at least one minute before retrying.
   https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api#exceeding-the-rate-limit *)
let resume_at ~now response =
  let primary =
    if response.rate_limit_remaining = Some 0 then response.rate_limit_reset else None in
  let secondary =
    if rate_limited response
    then Option.map (fun seconds -> now +. float_of_int seconds) response.retry_after_s
    else None in
  match primary, secondary with
  | Some a, Some b -> Some (Float.max a b)
  | Some t, None | None, Some t -> Some t
  | None, None when response.status = 429 -> Some (now +. Masc_time_constants.minute)
  | None, None -> None

(* A response from a concurrent intake may extend the wait. An older
   response must not shorten it. No lock is held across the network. *)
let rec extend held until =
  match Atomic.get held with
  | Some t when t >= until -> ()
  | previous ->
      if not (Atomic.compare_and_set held previous (Some until)) then extend held until

let public_get ~now ~start : public_get =
  let held = Atomic.make None in
  fun () ->
    let request = start () and limited = ref false in
    fun ~url ->
      if !limited || Option.fold ~none:false ~some:(fun t -> now () < t) (Atomic.get held)
      then Rate_limited
      else
        match request ~url with
        | None -> Unavailable
        | Some response ->
            if rate_limited response || response.rate_limit_remaining = Some 0 then (
              limited := true;
              Option.iter (extend held) (resume_at ~now:(now ()) response));
            Response response

(* No redirects or retries. One ordinary HTTP timeout for all the optional
   reads in this intake. An expired batch does not start a new process. *)
let anonymous () =
  let module Http = Tool_local_runtime_http in
  let deadline = lazy (Monotonic_deadline.after ~seconds:(float_of_int Http.default_timeout_sec)) in
  fun ~url ->
    let seconds = int_of_float (Monotonic_deadline.remaining_seconds (Lazy.force deadline)) in
    if seconds = 0 then None else
    match run (Public seconds) ~url with
    | Ok response when String.length response.body <= Http.default_json_max_response_bytes ->
        Some response
    | Ok _ | Error _ -> None
    | exception (Unix.Unix_error _ | Sys_error _ | Eio.Io _) -> None

let anonymous_get = public_get ~now:Time_compat.now ~start:anonymous

let public_pulls ?(get = anonymous_get) () =
  let request = get () in
  fun ~slug ~number ->
    if number <= 0 then Unavailable else
    match Github_dotcom.repository slug with
    | Error _ -> Unavailable
    | Ok (owner, name) ->
        let url = Printf.sprintf "%s/repos/%s/%s/pulls/%d"
            Github_dotcom.rest_api_url owner name number in
        request ~url
