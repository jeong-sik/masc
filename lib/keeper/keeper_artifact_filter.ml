let program_name = "masc-result-filter"
let maximum_filter_bytes = 8192

type input =
  | Json
  | Json_lines
  | Text

type refusal =
  | Not_compiled of string
  | Failed of string
  | Answer_too_long of string
  | Memory_exceeded
  | Fuel_exceeded
  | Stopped

type reply =
  | Answer of
      { input : input
      ; content : string
      }
  | Refused of refusal

type error =
  | Not_installed of string
  | Program_failed of string

let input_to_string = function
  | Json -> "json"
  | Json_lines -> "json-lines"
  | Text -> "text"
;;

(* The first line names what happened and the rest is the answer or the
   reason. tools/result-filter/src/main.rs writes both. *)
let reply_of_output output =
  match String.index_opt output '\n' with
  | None -> Error (Program_failed "it answered no first line")
  | Some newline ->
    let rest = String.sub output (newline + 1) (String.length output - newline - 1) in
    (match String.sub output 0 newline with
     | "answer json" -> Ok (Answer { input = Json; content = rest })
     | "answer json-lines" -> Ok (Answer { input = Json_lines; content = rest })
     | "answer text" -> Ok (Answer { input = Text; content = rest })
     | "refused not-compiled" -> Ok (Refused (Not_compiled rest))
     | "refused failed" -> Ok (Refused (Failed rest))
     | "refused answer-bytes" -> Ok (Refused (Answer_too_long rest))
     | "refused memory-bytes" -> Ok (Refused Memory_exceeded)
     | "refused fuel" -> Ok (Refused Fuel_exceeded)
     | "refused stopped" -> Ok (Refused Stopped)
     | line -> Error (Program_failed (Printf.sprintf "it answered an unknown first line %S" line)))
;;

let request ~filter content =
  let length = Bytes.create 4 in
  Bytes.set_int32_le length 0 (Int32.of_int (String.length filter));
  String.concat "" [ Bytes.unsafe_to_string length; filter; content ]
;;

(* Each run can hold memory_bytes, so the runs side by side are what bounds the
   memory of all of them. A call over the number waits its turn. The number is
   read at the first call, as a semaphore keeps the size it was made with. *)
let slots_mutex = Mutex.create ()
let slots_made = ref None

let slots () =
  Mutex.protect slots_mutex (fun () ->
    match !slots_made with
    | Some slots -> slots
    | None ->
      let slots = Eio.Semaphore.make (Env_config_keeper.KeeperResultFilter.concurrent ()) in
      slots_made := Some slots;
      slots)
;;

let with_slot run =
  let slots = slots () in
  Eio.Semaphore.acquire slots;
  Eio_guard.protect ~finally:(fun () -> Eio.Semaphore.release slots) run
;;

(* Room for the first line beside the answer or a reason. *)
let first_line_bytes = 1024

let run ~base_path ~answer_bytes ~filter content =
  match
    Native_addon_program.executable ~package_directory:"" Lane_addon_types.Beside_masc program_name
  with
  | Error reason -> Error (Not_installed reason)
  | Ok program ->
    let argv =
      [ program
      ; "--memory-bytes"
      ; string_of_int (Env_config_keeper.KeeperResultFilter.memory_bytes ())
      ; "--fuel"
      ; string_of_int (Env_config_keeper.KeeperResultFilter.fuel ())
      ; "--answer-bytes"
      ; string_of_int answer_bytes
      ]
    in
    (* No timeout: a wall-clock limit would end a short run on a busy host. Fuel
       ends an endless filter in seconds, but it counts a large copy as one
       instruction, so a filter that only copies can hold its slot for minutes.
       The turn's cancellation stops either. *)
    let (status, _, stderr), stdout =
      Process_output_capture.with_stdout_bytes
        ~stdout_limit:(answer_bytes + first_line_bytes)
        ~capture_dir:
          (Filename.concat
             (Common.masc_dir_from_base_path ~base_path)
             Masc_entry.(name Execute_output))
        (fun output_capture ->
           Process_eio.run_argv_with_stdin_and_status_split
             ~env:[||]
             ~output_capture
             ~stdin_content:(request ~filter content)
             argv)
    in
    (match status, stdout with
     | Unix.WEXITED 0, Ok output -> reply_of_output output
     | Unix.WEXITED 0, Error reason ->
       Error (Program_failed (Process_output_capture.stdout_error_message reason))
     | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), (Ok _ | Error _) ->
       Error
         (Program_failed
            (Printf.sprintf "%s: %s" (Process_exit_text.label status) (String.trim stderr))))
;;
