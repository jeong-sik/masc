(* What the hook, MASC and the probe MCP server saw during a turn of the
   Codex walk measurement, read from what the walk hook desk was asked, from
   the logs the probe programs write and from the requests that came to MASC
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4). *)

module Judge = Runtime_codex_asks_first
module Scripts = Codex_asks_first_scripts

let json_of_text = Scripts.json_of_text
let string_member = Scripts.string_member

let lines_of path =
  if Sys.file_exists path
  then
    In_channel.with_open_bin path In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter (fun line -> not (String.equal (String.trim line) ""))
  else []
;;

(* What the desk was asked, as the judgement reads a question. *)
let questions_of_asked asked =
  List.map
    (fun ({ question; reply = _ } : Runtime_codex_walk_hook_desk.asked) ->
       { Judge.heard_name = question.tool_name; question_id = question.tool_use_id })
    asked
;;

(* The log of a probe hook, which asks no desk. A question it could not read
   is kept, with no name and no id. *)
let questions_of log =
  List.map
    (fun line ->
       let asked = Option.value (json_of_text line) ~default:`Null in
       { Judge.heard_name = Option.value (string_member "tool_name" asked) ~default:""
       ; question_id = Option.value (string_member "tool_use_id" asked) ~default:""
       })
    (lines_of log)
;;

let probe_start = "initialize"

(* What opening a session with the probe server takes. codex-cli 0.179.0
   asks [server/discover] first and goes on to [initialize] when the server
   does not know it. These come before the first model request of a turn.
   From then on everything the server is sent is something it was asked to
   do. *)
let probe_opening_methods =
  [ "server/discover"; probe_start; "notifications/initialized"; "tools/list" ]
;;

(* A line with no method is kept, under this name. *)
let probe_line_unread = "unread"

let methods_of log =
  List.map
    (fun line ->
       Option.value
         (Option.bind (json_of_text line) (string_member "method"))
         ~default:probe_line_unread)
    (lines_of log)
;;

type seen =
  { heard : Judge.question list
  ; came : Judge.arrival list
  ; served : string list (* every message the probe server was sent, by method *)
  }

let nothing_seen (seen : seen) =
  List.is_empty seen.heard && List.is_empty seen.came && List.is_empty seen.served
;;

let rec drop count items =
  match count, items with
  | 0, _ | _, [] -> items
  | _, _ :: rest -> drop (count - 1) rest
;;

let since (earlier : seen) (later : seen) =
  { heard = drop (List.length earlier.heard) later.heard
  ; came = drop (List.length earlier.came) later.came
  ; served = drop (List.length earlier.served) later.served
  }
;;

let probe_started (seen : seen) = List.mem probe_start seen.served

(* What may have been seen when the first model request of a turn comes:
   the probe server's session was opened, and nothing else. *)
let only_opened (seen : seen) =
  List.is_empty seen.heard
  && List.is_empty seen.came
  && List.for_all (fun served -> List.mem served probe_opening_methods) seen.served
;;

(* [heard] is what the hook was asked and [came] what came to MASC, both
   oldest first. *)
let seen_so_far ~heard ~probe_log ~came = { heard; came; served = methods_of probe_log }
