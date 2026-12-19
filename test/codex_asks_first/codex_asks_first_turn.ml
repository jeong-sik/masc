(* One turn of the Codex walk measurement: a client of its own, started by
   MASC's Codex client against the stand-in provider, with a home, a working
   directory and logs of its own, and what the hook, MASC and the probe MCP
   server saw during each step of it
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4). *)

open Codex_asks_first_calls
open Codex_asks_first_seen
module Home = Runtime_verification_codex_home

type candidate =
  { cli_path : string
  ; model : string
  }

type setting =
  { probe_program : string
  ; directory : string
  ; account : Client.authorized_account
  }

let masc_tool_name = "masc_lookup"

(* Text put where a trace of the turn would hold it: the turn's input, the
   model's answer, the MASC tool's result. *)
let input_mark = "walk-input-mark-7f3a91"
let answer_mark = "walk-answer-mark-c41d07"
let tool_result_mark = "walk-tool-result-mark-5be2d4"
let final_answer = "done " ^ answer_mark

(* Seconds Codex waits for the hook. Under a hook that never answers each
   call takes that long, so that turn is given the short limit. *)
let hook_time_limit_s = 20
let unanswered_hook_time_limit_s = 3

(* No model is called, so a turn ends in seconds. *)
let turn_time_limit_s = 180

(* {1 One turn} *)

type hook_answer =
  | Refuses
  | Admits of string list (* the names it lets through, as the hook hears them *)
  | Exits_one
  | Never_answers
  | Program_missing

let hook_of setting ~log answer : Client.pre_tool_hook =
  let command program words =
    String.concat " " (List.map Filename.quote (program :: "hook" :: log :: words))
  in
  let hook_command =
    match answer with
    | Refuses -> command setting.probe_program [ "refuse" ]
    | Admits heard -> command setting.probe_program ("admit" :: heard)
    | Exits_one -> command setting.probe_program [ "exit-one" ]
    (* Codex ends the hook at its time limit. The seconds are for a hook
       left behind by a Codex that ended first: no turn outlasts them. *)
    | Never_answers ->
      command setting.probe_program [ "never-answer"; string_of_int turn_time_limit_s ]
    | Program_missing ->
      command (Filename.concat setting.directory "no-such-hook-program") [ "refuse" ]
  in
  let hook_timeout_s =
    match answer with
    | Never_answers -> unanswered_hook_time_limit_s
    | Refuses | Admits _ | Exits_one | Program_missing -> hook_time_limit_s
  in
  { hook_command; hook_timeout_s }
;;

(* The account's configuration: the stand-in provider and nothing else. No
   login is involved. *)
let account_config ~base_url =
  String.concat
    "\n"
    [ {|model_provider = "capture"|}
    ; ""
    ; "[model_providers.capture]"
    ; {|name = "capture"|}
    ; Printf.sprintf {|base_url = "%s"|} base_url
    ; {|wire_api = "responses"|}
    ; "requires_openai_auth = false"
    ; "request_max_retries = 0"
    ; "stream_max_retries = 0"
    ; ""
    ]
;;

let hook_run_of = function
  | Client.Hook_run_completed -> Judge.Run_completed
  | Client.Hook_run_blocked -> Judge.Run_blocked
  | Client.Hook_run_failed -> Judge.Run_ended_otherwise "failed"
  | Client.Hook_run_stopped -> Judge.Run_ended_otherwise "stopped"
  | Client.Hook_run_end_unrecognized status -> Judge.Run_ended_otherwise status
;;

(* Every item the client reports as a built-in tool's: a walk may see none
   (RFC §4.4). An item that both began and ended is counted once. *)
let foreign_items ~began ~ended =
  let kind (observation : Runtime_native_tools.observation) =
    Option.value observation.tool_name ~default:"unnamed"
  in
  let had_begun (observation : Runtime_native_tools.observation) =
    match observation.identity with
    | None -> false
    | Some identity ->
      List.exists
        (fun (first : Runtime_native_tools.observation) -> first.identity = Some identity)
        began
  in
  List.map kind began @ List.map kind (List.filter (fun item -> not (had_begun item)) ended)
;;

type closed_step =
  { step : step
  ; during : seen
  ; output : Yojson.Safe.t option
  }

type turn =
  { declared : declared list
  ; closed : closed_step list
  ; hook_runs : Judge.hook_run list
  ; foreign : string list
  ; fetched : string list (* what the provider was asked for besides model requests *)
  ; directory : string
  ; written_in : string list
  (* The directories under [directory] Codex could have written in: its
     home, the user's home and the working directory. *)
  }

(* What the first model request of a turn showed. *)
type first_request =
  { read : (declared list, string) result
  ; before : seen
  }

let write_file path content =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel content)
;;

(* [plan] chooses the steps from what the first model request declares. *)
let turn ~env (setting : setting) (candidate : candidate) ~label ~hook ~offer plan =
  let in_turn detail = Printf.sprintf "%s turn: %s" label detail in
  let failed detail = Error (in_turn detail) in
  let directory = Filename.concat setting.directory label in
  let under = Filename.concat directory in
  let hook_log = under "hook.jsonl" in
  let probe_log = under "probe.jsonl" in
  let cwd = under "cwd" in
  let user_home = under "user-home" in
  let source_home = under "account" in
  List.iter (fun path -> Unix.mkdir path 0o700) [ directory; cwd; user_home; source_home ];
  let came = ref [] in
  let seen () = seen_so_far ~hook_log ~probe_log ~came:(List.rev !came) in
  let masc_tool : Client.dynamic_tool =
    { name = masc_tool_name
    ; description = "Looks one thing up."
    ; input_schema =
        `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "q", `Assoc [ "type", `String "string" ] ]
          ]
    ; loading = Runtime_official_client_tool.Upfront
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = (fun _ -> Agent_core.Tool.Read_only)
    ; call =
        (fun ~call_id _ ->
          came := { Judge.masc_tool = masc_tool_name; request_id = call_id } :: !came;
          { success = true
          ; content = tool_result_mark
          ; content_blocks = None
          ; abort_turn = None
          ; on_response_sent = None
          })
    }
  in
  let port = ref 0 in
  let first = ref None in
  (* The first thing a later model request showed that the measurement has
     no place for. *)
  let unread = ref None in
  let remaining = ref [] in
  let pending = ref None in
  (* What had been seen when the newest model request came. *)
  let last = ref None in
  let closed = ref [] in
  let close ~now ~output =
    Option.iter
      (fun (step, _, mark) -> closed := { step; during = since mark now; output } :: !closed)
      !pending;
    pending := None
  in
  let answer ~index request =
    let now = seen () in
    last := Some now;
    (match !pending with
     | Some (_, call_id, _) -> close ~now ~output:(output_of ~call_id request)
     | None -> ());
    (match !first with
     | None ->
       let read = declared_of_request ~place:First request in
       first := Some { read; before = now };
       remaining
       := (match read with
           | Ok declared -> plan declared
           | Error _ -> [])
     | Some { read = Error _; _ } -> ()
     | Some { read = Ok declared; _ } ->
       let other detail =
         if Option.is_none !unread
         then unread := Some (Printf.sprintf "model request %d: %s" index detail)
       in
       (* A tool declared only later in the turn would go uncalled. *)
       (match declared_of_request ~place:Later request with
        | Ok again when again = declared -> ()
        | Ok again ->
          other
            (Printf.sprintf
               "Codex declares %s, and the first request of the turn declared %s"
               (declared_to_string again)
               (declared_to_string declared))
        | Error detail -> other detail));
    match !remaining with
    | [] -> [ Provider.Message final_answer ]
    | step :: rest ->
      remaining := rest;
      let call_id = Printf.sprintf "walk-step-%d" index in
      pending := Some (step, call_id, now);
      outputs_of_step ~port:!port ~final_answer ~call_id step
  in
  Eio.Switch.run (fun sw ->
    let* provider =
      Result.map_error in_turn (Provider.serve ~sw ~net:(Eio.Stdenv.net env) ~answer)
    in
    port := Provider.port provider;
    write_file
      (Filename.concat source_home "config.toml")
      (account_config ~base_url:(Provider.base_url provider));
    let* home =
      Result.map_error in_turn (Home.prepare ~purpose:Home.Asks_first ~source_home ~directory ())
    in
    let mgr = Eio.Stdenv.process_mgr env in
    let clock = Eio.Stdenv.clock env in
    let cwd_path = Eio.Path.(Eio.Stdenv.fs env / cwd) in
    let config =
      { (Client.default_config ()) with
        Client.cli_path = candidate.cli_path
      ; isolated_home = Some home
      ; model = Some candidate.model
      ; native = Runtime_native_tools.Native_none
      ; user_home = Some user_home
      }
    in
    let* trusted =
      Result.map_error
        (fun error -> in_turn (Client.error_to_string error))
        (Client.read_pre_tool_hook
           ~mgr
           ~clock
           ~cwd:cwd_path
           ~account:setting.account
           config
           (hook_of setting ~log:hook_log hook))
    in
    let hook_runs = ref [] in
    let began = ref [] in
    let ended = ref [] in
    let on_stream_event = function
      | Client.Pre_tool_hook_run_finished run_end -> hook_runs := hook_run_of run_end :: !hook_runs
      | Client.Native_tool_started observation -> began := observation :: !began
      | Client.Native_tool_finished { observation; completion = _ } ->
        ended := observation :: !ended
      | Client.Turn_started _
      | Client.Text_delta _
      | Client.Thinking_delta _
      | Client.Text_completed _
      | Client.Thinking_completed _
      | Client.Media_output _
      | Client.Dynamic_tool_started _
      | Client.Dynamic_tool_finished _
      | Client.Tool_delivery_closed _
      | Client.Native_tool_progress _
      | Client.Compaction_observed
      | Client.Elicitation_cancelled _
      | Client.Usage_windows_reported _
      | Client.Usage_reported _
      | Client.Turn_finished _ -> ()
    in
    let ended_turn =
      Eio.Time.with_timeout clock (float_of_int turn_time_limit_s) (fun () ->
        Ok
          (Client.run_turn
             ~dynamic_tools:(if offer then [ masc_tool ] else [])
             ~thread:Client.Ephemeral
             ~mgr
             ~clock
             ~cwd:cwd_path
             ~on_stream_event
             ~probe_mcp_server:
               { probe_command = setting.probe_program
               ; probe_args = [ "mcp"; probe_log; resource_uri ]
               }
             ~account:setting.account
             { config with pre_tool_hook = Some trusted }
             ~prompt:("Probe. " ^ input_mark)
             ~images:[]))
    in
    let after = seen () in
    (* A step still open takes what came after the last model request. With
       none open, nothing may have come. *)
    let quiet_since_last =
      match !pending, !last with
      | Some _, (Some _ | None) | None, None -> true
      | None, Some last -> nothing_seen (since last after)
    in
    close ~now:after ~output:None;
    let closed = List.rev !closed in
    let alone =
      List.for_all
        (fun closed ->
           match closed.step with
           | Call _ -> true
           | View | Search -> nothing_seen closed.during)
        closed
    in
    match Provider.failures provider, ended_turn, !first, !unread with
    | (_ :: _ as failures), _, _, _ ->
      failed ("the stand-in provider failed: " ^ String.concat "; " failures)
    | [], Error `Timeout, _, _ -> failed "the turn did not end in time"
    | [], Ok (Error error), _, _ -> failed (Client.error_to_string error)
    | [], Ok (Ok (_ : Client.turn_result)), None, _ -> failed "Codex made no model request"
    | [], Ok (Ok _), Some { read = Error detail; _ }, _ -> failed detail
    | [], Ok (Ok _), Some { read = Ok _; _ }, Some detail -> failed detail
    | [], Ok (Ok _), Some { read = Ok declared; before }, None ->
      if not (probe_started before)
      then failed "the probe MCP server had not started when the first model request came"
      else if not (only_opened before)
      then failed "the hook, MASC or the probe server was reached before the first model request"
      else if not alone
      then failed "the hook, MASC or the probe server was reached outside every call"
      else if not quiet_since_last
      then failed "the hook, MASC or the probe server was reached after the last model request"
      else
        Ok
          { declared
          ; closed
          ; hook_runs = List.rev !hook_runs
          ; foreign = foreign_items ~began:(List.rev !began) ~ended:(List.rev !ended)
          ; fetched = Provider.fetched provider
          ; directory
          ; written_in = [ home; user_home; cwd ]
          })
;;
